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

import BitChordCore
import CryptoKit
import Foundation
import os

/// Policy and integrity verification for Automix's Core ML analysis models
/// (`BeatThisFinal0.mlmodelc` and `VocalsUmxhq.mlmodelc`).
public enum AnalysisModelPolicy {

    /// Whether a model asset may be opened for Core ML inference.
    ///
    /// Missing or digest-mismatched models are refused so playback stays on ordinary crossfade
    /// without crashing or blocking.
    public static func canAnalyze(available: Bool, digestMatches: Bool) -> Bool {
        available && digestMatches
    }

    /// Computes a deterministic lowercase hex SHA-256 digest over a regular file or a compiled
    /// `.mlmodelc` directory bundle, streaming file contents in 64 KiB chunks.
    public static func sha256Hex(of url: URL, fileManager: FileManager = .default) throws -> String {
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else {
            throw AnalysisModelError.invalidBundle
        }

        var hasher = SHA256()
        if !isDirectory.boolValue {
            try update(&hasher, withFileAt: standardized)
            return hexString(hasher.finalize())
        }

        let files = try regularFiles(under: standardized, fileManager: fileManager)
        guard !files.isEmpty else { throw AnalysisModelError.invalidBundle }

        for entry in files {
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0]))
            var bigEndianSize = UInt64(entry.size).bigEndian
            withUnsafeBytes(of: &bigEndianSize) { hasher.update(bufferPointer: $0) }
            try update(&hasher, withFileAt: entry.url)
        }
        return hexString(hasher.finalize())
    }

    /// Verifies that `url` exists on disk and its SHA-256 digest matches `expectedSHA256`.
    public static func verifyDigest(
        at url: URL,
        expectedSHA256: String,
        fileManager: FileManager = .default
    ) -> Bool {
        let expected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !expected.isEmpty else { return false }
        guard let actual = try? sha256Hex(of: url, fileManager: fileManager) else { return false }
        return actual == expected
    }

    /// Total logical byte size of a file or directory bundle.
    public static func byteSize(of url: URL, fileManager: FileManager = .default) -> Int64 {
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            let size = (try? standardized.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Int64(size)
        }
        guard let files = try? regularFiles(under: standardized, fileManager: fileManager) else { return 0 }
        return files.reduce(0) { $0 + $1.size }
    }

    // MARK: - Hashing internals

    private struct BundleFile {
        let relativePath: String
        let url: URL
        let size: Int64
    }

    private static let chunkSize = 64 * 1024

    private static func regularFiles(under root: URL, fileManager: FileManager) throws -> [BundleFile] {
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard
            let enumerator = fileManager.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: []
            )
        else {
            throw AnalysisModelError.invalidBundle
        }

        var entries: [BundleFile] = []
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let resolvedPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedPath.hasPrefix(rootPrefix) else { continue }
            let relativePath = String(resolvedPath.dropFirst(rootPrefix.count))
            entries.append(BundleFile(relativePath: relativePath, url: fileURL, size: Int64(values.fileSize ?? 0)))
        }
        entries.sort { $0.relativePath < $1.relativePath }
        return entries
    }

    private static func update(_ hasher: inout SHA256, withFileAt url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// The two compiled Core ML analysis models Automix uses.
public enum AnalysisModelAsset: String, CaseIterable, Sendable {
    case beatThis = "BeatThisFinal0"
    case vocals = "VocalsUmxhq"

    public var bundleName: String { "\(rawValue).mlmodelc" }

    /// The compiled model directory bundled inside `BitChordKit`, if present.
    public var bundledURL: URL? {
        AutomixModel(rawValue: rawValue)?.bundledURL
    }
}

/// Expected identity and integrity metadata for one analysis model bundle.
public struct AnalysisModelDescriptor: Sendable, Equatable {
    public let asset: AnalysisModelAsset
    public let expectedSHA256: String
    public let expectedBytes: Int64

    public init(asset: AnalysisModelAsset, expectedSHA256: String, expectedBytes: Int64 = 0) {
        self.asset = asset
        self.expectedSHA256 = expectedSHA256
        self.expectedBytes = expectedBytes
    }
}

/// Lifecycle state of an on-demand analysis model managed by ``AnalysisModelStore``.
public enum AnalysisModelState: Sendable, Equatable {
    case idle
    case downloading(progress: Double)
    case verifying
    case installed(URL)
    case failed(String)
}

/// Errors surfaced by ``AnalysisModelPolicy`` and ``AnalysisModelStore``.
public enum AnalysisModelError: Error, Sendable, Equatable {
    case invalidBundle
    case digestMismatch(expected: String, actual: String)
    case fetchFailed(String)
    case busy
}

/// Offline-testable on-demand delivery lifecycle for Core ML analysis models: verified staging,
/// SHA-256 integrity checks, atomic install/replace, retry, progress reporting, idle-only deletion,
/// and startup cleanup of interrupted staging artifacts.
///
/// Bundled `.mlmodelc` resources remain untouched; this store owns only its injected storage root.
public final class AnalysisModelStore: @unchecked Sendable {
    private static let logger = BitChordLogging.logger("Automix")

    public let storageDirectory: URL
    public var installedDirectory: URL { storageDirectory.appendingPathComponent("installed", isDirectory: true) }
    public var stagingDirectory: URL { storageDirectory.appendingPathComponent("staging", isDirectory: true) }

    private let isIdle: @Sendable () -> Bool
    private let fileManager: FileManager
    private let lock = NSLock()
    private var states: [AnalysisModelAsset: AnalysisModelState] = [:]

    public init(
        storageDirectory: URL,
        isIdle: @escaping @Sendable () -> Bool = { true },
        fileManager: FileManager = .default
    ) {
        self.storageDirectory = storageDirectory
        self.isIdle = isIdle
        self.fileManager = fileManager
    }

    public func state(for asset: AnalysisModelAsset) -> AnalysisModelState {
        withLock { states[asset] ?? .idle }
    }

    /// Destination path for an installed model bundle (may not exist yet).
    public func installedURL(for asset: AnalysisModelAsset) -> URL {
        installedDirectory.appendingPathComponent(asset.bundleName, isDirectory: true)
    }

    /// Removes any leftover partial downloads or temp staging directories left behind by a crash
    /// or killed process before launch. Never touches installed or bundled models.
    @discardableResult
    public func cleanupInterruptedStaging() -> Int {
        guard let entries = try? fileManager.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil)
        else { return 0 }
        var removed = 0
        for entry in entries {
            do {
                try fileManager.removeItem(at: entry)
                removed += 1
            } catch {
                Self.logger.warning(
                    """
                    Failed to remove stale staging item \(entry.lastPathComponent, privacy: .public):\
                     \(error.localizedDescription, privacy: .public)
                    """
                )
            }
        }
        return removed
    }

    /// Resolves a usable model URL if an installed copy passes digest verification, or optionally
    /// falls back to the bundled resource. Leftover files under `staging/` are never exposed.
    public func resolvedURL(
        for descriptor: AnalysisModelDescriptor,
        fallbackBundled: Bool = true
    ) -> URL? {
        let candidate = installedURL(for: descriptor.asset)
        let available = fileManager.fileExists(atPath: candidate.path)
        if available {
            let digestMatches = AnalysisModelPolicy.verifyDigest(
                at: candidate,
                expectedSHA256: descriptor.expectedSHA256,
                fileManager: fileManager
            )
            if AnalysisModelPolicy.canAnalyze(available: available, digestMatches: digestMatches) {
                return candidate
            }
            Self.logger.warning(
                "Installed model \(descriptor.asset.bundleName, privacy: .public) failed digest check; refusing load")
        }
        return fallbackBundled ? descriptor.asset.bundledURL : nil
    }

    /// Downloads/stages `descriptor` into an isolated temp path, verifies its SHA-256 digest, and
    /// atomically moves/replaces it into `installed/`. Retries up to `maxAttempts` times on fetch
    /// or integrity errors while leaving any previously installed valid bundle intact.
    @discardableResult
    public func install(
        _ descriptor: AnalysisModelDescriptor,
        maxAttempts: Int = 2,
        onProgress: (@Sendable (Double) -> Void)? = nil,
        fetch: @Sendable (_ stagingURL: URL, _ reportProgress: @Sendable (Double) -> Void) async throws -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let attempts = max(1, maxAttempts)
        let expected = descriptor.expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let destination = installedURL(for: descriptor.asset)
        let priorState: AnalysisModelState =
            fileManager.fileExists(atPath: destination.path) ? .installed(destination) : .idle

        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: installedDirectory, withIntermediateDirectories: true)

        var lastError: Error = AnalysisModelError.invalidBundle
        for attempt in 1...attempts {
            do {
                try Task.checkCancellation()
            } catch {
                setState(priorState, for: descriptor.asset)
                throw error
            }

            let stagingURL = stagingDirectory.appendingPathComponent(
                "\(descriptor.asset.bundleName).\(UUID().uuidString).tmp",
                isDirectory: true
            )
            defer {
                if fileManager.fileExists(atPath: stagingURL.path) {
                    try? fileManager.removeItem(at: stagingURL)
                }
            }

            setState(.downloading(progress: 0), for: descriptor.asset)
            onProgress?(0)

            do {
                try await fetch(stagingURL) { [self] rawProgress in
                    let clamped = min(max(rawProgress, 0), 1)
                    setState(.downloading(progress: clamped), for: descriptor.asset)
                    onProgress?(clamped)
                }
                try Task.checkCancellation()

                setState(.verifying, for: descriptor.asset)
                let stagedExists = fileManager.fileExists(atPath: stagingURL.path)
                let actual =
                    stagedExists
                    ? ((try? AnalysisModelPolicy.sha256Hex(of: stagingURL, fileManager: fileManager)) ?? "") : ""
                let digestMatches = !expected.isEmpty && actual == expected
                guard AnalysisModelPolicy.canAnalyze(available: stagedExists, digestMatches: digestMatches) else {
                    throw AnalysisModelError.digestMismatch(expected: expected, actual: actual)
                }

                try Task.checkCancellation()
                try installAtomically(from: stagingURL, to: destination)
                setState(.installed(destination), for: descriptor.asset)
                onProgress?(1)
                return destination
            } catch is CancellationError {
                setState(priorState, for: descriptor.asset)
                throw CancellationError()
            } catch {
                lastError = error
                Self.logger.warning(
                    """
                    Model \(descriptor.asset.bundleName, privacy: .public) staging attempt \(attempt)/\(attempts)\
                     failed: \(String(describing: error), privacy: .public)
                    """
                )
            }
        }

        let failure = lastError as? AnalysisModelError ?? AnalysisModelError.fetchFailed(lastError.localizedDescription)
        setState(.failed(String(describing: failure)), for: descriptor.asset)
        throw failure
    }

    /// Deletes an installed on-demand model and any leftover staging entries for that asset,
    /// refusing deletion while analysis is active (`isIdle() == false`).
    @discardableResult
    public func deleteIfIdle(_ asset: AnalysisModelAsset) throws -> Bool {
        guard isIdle() else { throw AnalysisModelError.busy }

        if let entries = try? fileManager.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix(asset.bundleName) {
                try? fileManager.removeItem(at: entry)
            }
        }

        let destination = installedURL(for: asset)
        let existed = fileManager.fileExists(atPath: destination.path)
        if existed {
            try fileManager.removeItem(at: destination)
        }
        setState(.idle, for: asset)
        return existed
    }

    // MARK: - Helpers

    private func installAtomically(from stagingURL: URL, to destination: URL) throws {
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(
                destination,
                withItemAt: stagingURL,
                backupItemName: nil,
                options: []
            )
        } else {
            try fileManager.moveItem(at: stagingURL, to: destination)
        }
    }

    private func setState(_ state: AnalysisModelState, for asset: AnalysisModelAsset) {
        withLock { states[asset] = state }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
