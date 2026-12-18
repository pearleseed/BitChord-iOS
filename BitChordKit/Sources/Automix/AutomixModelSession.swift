// Copyright (C) 2026 Kushagra Singh
//
// This program is free software: you can redistribute it and/or modify it
// under the terms of the GNU General Public License as published by the
// Free Software Foundation, either version 3 of the License, or (at your
// option) any later version.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// General Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program. If not, see <https://www.gnu.org/licenses/>.

import Accelerate
import BitChordCore
import CoreML
import Foundation
import os

/// The CPU/accelerator budget for Automix's background analysis, not its audible mix algorithm.
public enum AutomixAnalysisBudget: String, Sendable, CaseIterable {
    /// Background QoS so analysis yields to decoding and playback.
    case efficient
    case balanced
    case performance

    /// The queue priority analysis runs at. Efficient mode yields rather than competing for a core.
    ///
    /// Android runs efficient mode at `THREAD_PRIORITY_BACKGROUND` and the others at the default
    /// priority. The iOS equivalents are one step up from the literal names: `.background` QoS is
    /// throttled to the point of being deferred outright while the device is busy or the app is in
    /// the background, and an analysis that lands after the transition it was for is worth nothing.
    var qos: DispatchQoS {
        self == .efficient ? .utility : .userInitiated
    }

    /// Uses CPU + Apple Neural Engine so inference never dispatches Metal GPU command buffers while
    /// the app is playing audio with the screen locked (background GPU work is rejected by iOS).
    var computeUnits: MLComputeUnits { .cpuAndNeuralEngine }
}

/// The two compiled Core ML models Automix ships as module resources.
enum AutomixModel: String {
    /// Beat This! `final0` (CPJKU, ISMIR 2024), 6-bit palettized ML Program. MIT code and weights.
    case beatThis = "BeatThisFinal0"
    /// open-unmix `umxhq` "vocals" target (Inria/SigSep), 8-bit quantized Neural Network. MIT weights.
    case vocals = "VocalsUmxhq"

    /// The bundled compiled model directory, or nil if the resource is missing from the build.
    var bundledURL: URL? {
        Bundle.module.url(forResource: rawValue, withExtension: "mlmodelc", subdirectory: "Models")
    }
}

/// One lazily opened Core ML session over a compiled `.mlmodelc` bundle.
///
/// Parsing and preparing an execution plan is too expensive to repeat per track, so one `MLModel`
/// is kept — but only while analysis is running: ``TrackAnalyzer`` calls ``release()`` the moment
/// nothing is in flight, freeing ANE and heap memory between transitions.
///
/// Everything here is optional. A missing model bundle or an unreadable plan resolves to nil, and
/// callers keep the DSP estimate they already had.
///
/// SAFETY: Model loading, prediction state, and release are serialized under `lock`.
final class AutomixModelSession: @unchecked Sendable {
    private static let logger = BitChordLogging.logger("Automix")

    /// Core ML is a system framework linked on all supported Apple platforms.
    static var isRuntimeAvailable: Bool { true }

    struct InputShape {
        let name: String
        let shape: [Int]
    }

    let modelURL: URL?
    private let expectedSHA256: String?
    private let inputName: String
    private let outputNames: [String]
    private let budget: @Sendable () -> AutomixAnalysisBudget
    private let lock = NSLock()

    private var model: MLModel?
    private var activeUnits: MLComputeUnits?
    private var unavailable = false

    init(
        modelURL: URL?,
        expectedSHA256: String? = nil,
        inputName: String,
        outputNames: [String],
        budget: @escaping @Sendable () -> AutomixAnalysisBudget = { .balanced }
    ) {
        self.modelURL = modelURL
        self.expectedSHA256 = expectedSHA256
        self.inputName = inputName
        self.outputNames = outputNames
        self.budget = budget
    }

    /// Runs a single-input Core ML prediction and passes ordered float outputs plus the primary
    /// input buffer to `read`.
    func run<T>(
        shape: [Int],
        fill: (UnsafeMutableBufferPointer<Float>) -> Void,
        read: (_ outputs: [UnsafeBufferPointer<Float>], _ input: UnsafeBufferPointer<Float>) -> T?
    ) -> T? {
        run(
            inputs: [InputShape(name: inputName, shape: shape)],
            fill: { _, buffer in fill(buffer) },
            read: read
        )
    }

    /// Runs a multi-input Core ML prediction and passes ordered float outputs plus the first
    /// input buffer to `read`.
    func run<T>(
        inputs: [InputShape],
        fill: (_ inputIndex: Int, _ buffer: UnsafeMutableBufferPointer<Float>) -> Void,
        read: (_ outputs: [UnsafeBufferPointer<Float>], _ primaryInput: UnsafeBufferPointer<Float>) -> T?
    ) -> T? {
        guard !inputs.isEmpty else { return nil }
        let preferredUnits = budget().computeUnits
        guard let loaded = openModel(preferredUnits: preferredUnits) else { return nil }

        do {
            let (provider, primaryScratch) = try makeProvider(inputs: inputs, fill: fill, for: loaded.model)
            let prediction = try predict(model: loaded.model, units: loaded.units, provider: provider)
            return try deliver(prediction: prediction, primaryScratch: primaryScratch, read: read)
        } catch {
            Self.logger.warning(
                """
                Inference failed for \(self.modelURL?.lastPathComponent ?? "model", privacy: .private):\
                 \(error.localizedDescription, privacy: .private)
                """
            )
            return nil
        }
    }

    /// Whether there is a compiled model directory to open. Checked before preparing spectrograms.
    var isConfigured: Bool {
        guard let modelURL else { return false }
        lock.lock()
        let knownUnavailable = unavailable
        lock.unlock()
        if knownUnavailable { return false }
        return FileManager.default.fileExists(atPath: modelURL.path)
    }

    /// Whether the compiled model loads cleanly right now.
    var isAvailable: Bool { openModel(preferredUnits: budget().computeUnits) != nil }

    /// Closes the Core ML model; the next `run` call reloads it.
    func release() {
        lock.lock()
        model = nil
        activeUnits = nil
        unavailable = false
        lock.unlock()
    }

    // MARK: - Session & Prediction

    private func openModel(preferredUnits: MLComputeUnits) -> (model: MLModel, units: MLComputeUnits)? {
        lock.lock()
        defer { lock.unlock() }
        return openModelLocked(preferredUnits: preferredUnits)
    }

    private func openModelLocked(preferredUnits: MLComputeUnits) -> (model: MLModel, units: MLComputeUnits)? {
        if let model, let activeUnits { return (model, activeUnits) }
        if unavailable { return nil }
        guard let modelURL else {
            unavailable = true
            return nil
        }
        let available = FileManager.default.fileExists(atPath: modelURL.path)
        let digestMatches =
            expectedSHA256.map { AnalysisModelPolicy.verifyDigest(at: modelURL, expectedSHA256: $0) } ?? true
        guard AnalysisModelPolicy.canAnalyze(available: available, digestMatches: digestMatches) else {
            unavailable = true
            Self.logger.warning(
                """
                Model \(modelURL.lastPathComponent, privacy: .private) skipped:\
                 available=\(available) digestMatches=\(digestMatches)
                """
            )
            return nil
        }

        for units in candidateComputeUnits(preferred: preferredUnits) {
            do {
                let opened = try MLModel(contentsOf: modelURL, configuration: makeConfiguration(units: units))
                self.model = opened
                self.activeUnits = units
                return (opened, units)
            } catch {
                Self.logger.warning(
                    """
                    Model \(modelURL.lastPathComponent, privacy: .private) failed on units \(units.rawValue):\
                     \(error.localizedDescription, privacy: .private)
                    """
                )
            }
        }
        unavailable = true
        return nil
    }

    private func resetAndOpenCPUFallback() -> MLModel? {
        lock.lock()
        defer { lock.unlock() }
        if activeUnits == .cpuOnly, let model { return model }
        model = nil
        activeUnits = nil
        unavailable = false
        return openModelLocked(preferredUnits: .cpuOnly)?.model
    }

    private func candidateComputeUnits(preferred: MLComputeUnits) -> [MLComputeUnits] {
        #if targetEnvironment(simulator)
            // Simulator executes Core ML on CPU only; retrying .cpuOnly after a failed CPU plan is redundant.
            return [.cpuOnly]
        #else
            return preferred == .cpuOnly ? [.cpuOnly] : [preferred, .cpuOnly]
        #endif
    }

    private func makeConfiguration(units: MLComputeUnits) -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = units
        if #available(iOS 17.4, macOS 14.4, *) {
            config.optimizationHints.reshapeFrequency = .infrequent
        }
        return config
    }

    private func predict(
        model: MLModel,
        units: MLComputeUnits,
        provider: MLDictionaryFeatureProvider
    ) throws -> MLFeatureProvider {
        do {
            return try model.prediction(from: provider)
        } catch {
            guard units != .cpuOnly else { throw error }
            Self.logger.warning(
                """
                Prediction failed on units \(units.rawValue) for\
                 \(self.modelURL?.lastPathComponent ?? "model", privacy: .private), retrying CPU-only:\
                 \(error.localizedDescription, privacy: .private)
                """
            )
            guard let fallback = resetAndOpenCPUFallback() else { throw error }
            return try fallback.prediction(from: provider)
        }
    }

    private func makeProvider(
        inputs: [InputShape],
        fill: (_ inputIndex: Int, _ buffer: UnsafeMutableBufferPointer<Float>) -> Void,
        for model: MLModel
    ) throws -> (MLDictionaryFeatureProvider, [Float]) {
        var featureMap: [String: MLFeatureValue] = [:]
        var primaryScratch: [Float] = []

        for (index, spec) in inputs.enumerated() {
            let count = spec.shape.reduce(1, *)
            guard count > 0 else {
                throw NSError(domain: "com.music.bitchord.automix", code: 1)
            }
            let expectedType =
                model.modelDescription.inputDescriptionsByName[spec.name]?.multiArrayConstraint?.dataType ?? .float32
            let arrayType: MLMultiArrayDataType = expectedType == .float16 ? .float16 : .float32

            var scratch = [Float](repeating: 0, count: count)
            scratch.withUnsafeMutableBufferPointer { fill(index, $0) }

            let multiArray = try MLMultiArray(shape: spec.shape.map(NSNumber.init(value:)), dataType: arrayType)
            writeFloats(scratch, into: multiArray, shape: spec.shape, dataType: arrayType)
            featureMap[spec.name] = MLFeatureValue(multiArray: multiArray)
            if index == 0 { primaryScratch = scratch }
        }

        return (try MLDictionaryFeatureProvider(dictionary: featureMap), primaryScratch)
    }

    private func deliver<T>(
        prediction: MLFeatureProvider,
        primaryScratch: [Float],
        read: (_ outputs: [UnsafeBufferPointer<Float>], _ primaryInput: UnsafeBufferPointer<Float>) -> T?
    ) throws -> T? {
        // Explicit outputNames preserves BeatTracker's [beat, downbeat] order regardless of dictionary iteration.
        var outputBuffers: [[Float]] = []
        outputBuffers.reserveCapacity(outputNames.count)
        for name in outputNames {
            guard let multiArray = prediction.featureValue(for: name)?.multiArrayValue else { return nil }
            outputBuffers.append(readFloats(from: multiArray))
        }

        return withOutputPointers(outputBuffers) { pointers in
            primaryScratch.withUnsafeBufferPointer { inputPointer in
                read(pointers, inputPointer)
            }
        }
    }

    private func withOutputPointers<T>(
        _ arrays: [[Float]],
        index: Int = 0,
        accumulated: [UnsafeBufferPointer<Float>] = [],
        body: ([UnsafeBufferPointer<Float>]) -> T?
    ) -> T? {
        if index == arrays.count { return body(accumulated) }
        return arrays[index].withUnsafeBufferPointer { pointer in
            withOutputPointers(arrays, index: index + 1, accumulated: accumulated + [pointer], body: body)
        }
    }

    // MARK: - Strided / Typed MLMultiArray Buffer Transfer

    private func writeFloats(
        _ source: [Float],
        into destination: MLMultiArray,
        shape: [Int],
        dataType: MLMultiArrayDataType
    ) {
        let strides = destination.strides.map(\.intValue)
        let isContiguous = strides == Self.contiguousStrides(for: shape)
        let count = source.count

        if dataType == .float32 {
            let dst = destination.dataPointer.assumingMemoryBound(to: Float.self)
            if isContiguous {
                _ = source.withUnsafeBufferPointer { buf in
                    memcpy(dst, buf.baseAddress, count * MemoryLayout<Float>.stride)
                }
                return
            }
            Self.scatter(source: source, shape: shape, strides: strides) { srcIndex, dstOffset in
                dst[dstOffset] = source[srcIndex]
            }
            return
        }

        let dst16 = destination.dataPointer.assumingMemoryBound(to: UInt16.self)
        if isContiguous {
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                var srcView = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base),
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<Float>.stride
                )
                var dstView = vImage_Buffer(
                    data: dst16,
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<UInt16>.stride
                )
                vImageConvert_PlanarFtoPlanar16F(&srcView, &dstView, vImage_Flags(kvImageNoFlags))
            }
            return
        }

        var converted = [UInt16](repeating: 0, count: count)
        source.withUnsafeBufferPointer { srcBuf in
            converted.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else { return }
                var srcView = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcBase),
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<Float>.stride
                )
                var dstView = vImage_Buffer(
                    data: dstBase,
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<UInt16>.stride
                )
                vImageConvert_PlanarFtoPlanar16F(&srcView, &dstView, vImage_Flags(kvImageNoFlags))
            }
        }
        Self.scatter(source: source, shape: shape, strides: strides) { srcIndex, dstOffset in
            dst16[dstOffset] = converted[srcIndex]
        }
    }

    private func readFloats(from source: MLMultiArray) -> [Float] {
        let shape = source.shape.map(\.intValue)
        let count = shape.reduce(1, *)
        guard count > 0 else { return [] }
        let strides = source.strides.map(\.intValue)
        let isContiguous = strides == Self.contiguousStrides(for: shape)

        var output = [Float](repeating: 0, count: count)
        if source.dataType == .float32 {
            let src = source.dataPointer.assumingMemoryBound(to: Float.self)
            if isContiguous {
                output.withUnsafeMutableBufferPointer { dst in
                    _ = memcpy(dst.baseAddress, src, count * MemoryLayout<Float>.stride)
                }
                return output
            }
            Self.gather(shape: shape, strides: strides) { dstIndex, srcOffset in
                output[dstIndex] = src[srcOffset]
            }
            return output
        }

        let src16 = source.dataPointer.assumingMemoryBound(to: UInt16.self)
        if isContiguous {
            output.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                var srcView = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: src16),
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<UInt16>.stride
                )
                var dstView = vImage_Buffer(
                    data: dstBase,
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<Float>.stride
                )
                vImageConvert_Planar16FtoPlanarF(&srcView, &dstView, vImage_Flags(kvImageNoFlags))
            }
            return output
        }

        var packed16 = [UInt16](repeating: 0, count: count)
        Self.gather(shape: shape, strides: strides) { dstIndex, srcOffset in
            packed16[dstIndex] = src16[srcOffset]
        }
        packed16.withUnsafeBufferPointer { srcBuf in
            output.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else { return }
                var srcView = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcBase),
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<UInt16>.stride
                )
                var dstView = vImage_Buffer(
                    data: dstBase,
                    height: 1,
                    width: vImagePixelCount(count),
                    rowBytes: count * MemoryLayout<Float>.stride
                )
                vImageConvert_Planar16FtoPlanarF(&srcView, &dstView, vImage_Flags(kvImageNoFlags))
            }
        }
        return output
    }

    private static func contiguousStrides(for shape: [Int]) -> [Int] {
        var strides = [Int](repeating: 1, count: shape.count)
        for index in stride(from: shape.count - 2, through: 0, by: -1) {
            strides[index] = strides[index + 1] * shape[index + 1]
        }
        return strides
    }

    private static func scatter(
        source: [Float],
        shape: [Int],
        strides: [Int],
        write: (_ srcIndex: Int, _ dstOffset: Int) -> Void
    ) {
        var flat = 0
        func step(_ dim: Int, _ offset: Int) {
            if dim == shape.count - 1 {
                let stride = strides[dim]
                for index in 0..<shape[dim] {
                    write(flat, offset + index * stride)
                    flat += 1
                }
                return
            }
            let stride = strides[dim]
            for index in 0..<shape[dim] {
                step(dim + 1, offset + index * stride)
            }
        }
        if !shape.isEmpty { step(0, 0) }
    }

    private static func gather(
        shape: [Int],
        strides: [Int],
        read: (_ dstIndex: Int, _ srcOffset: Int) -> Void
    ) {
        var flat = 0
        func step(_ dim: Int, _ offset: Int) {
            if dim == shape.count - 1 {
                let stride = strides[dim]
                for index in 0..<shape[dim] {
                    read(flat, offset + index * stride)
                    flat += 1
                }
                return
            }
            let stride = strides[dim]
            for index in 0..<shape[dim] {
                step(dim + 1, offset + index * stride)
            }
        }
        if !shape.isEmpty { step(0, 0) }
    }
}
