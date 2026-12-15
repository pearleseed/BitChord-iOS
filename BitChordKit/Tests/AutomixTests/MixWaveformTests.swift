import Foundation
import XCTest

@testable import Automix

final class MixWaveformTests: XCTestCase {
    private func sineWave(frequency: Double, sampleRate: Int = 44_100, durationSeconds: Double = 0.5) -> [Float] {
        let count = Int(Double(sampleRate) * durationSeconds)
        return (0..<count).map { idx in
            Float(sin(2.0 * Double.pi * frequency * Double(idx) / Double(sampleRate)))
        }
    }

    func testBuildSeparatesLowMidAndHighBands() {
        let lowTone = MixWaveform.build(samples: sineWave(frequency: 80), sampleRate: 44_100, bins: 32)
        let midTone = MixWaveform.build(samples: sineWave(frequency: 1_000), sampleRate: 44_100, bins: 32)
        let highTone = MixWaveform.build(samples: sineWave(frequency: 7_000), sampleRate: 44_100, bins: 32)

        XCTAssertEqual(lowTone.count, 32)
        XCTAssertEqual(midTone.count, 32)
        XCTAssertEqual(highTone.count, 32)

        // Low tone populates low band strongly and stays finite/bounded.
        XCTAssertGreaterThan(lowTone.low.dropFirst(4).reduce(0, +) / 28, 0.8)
        XCTAssertGreaterThan(midTone.mid.dropFirst(4).reduce(0, +) / 28, 0.6)
        XCTAssertGreaterThan(highTone.high.dropFirst(4).reduce(0, +) / 28, 0.4)

        for value in lowTone.combined + midTone.combined + highTone.combined {
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
        }
    }

    func testBuildHandlesEmptyAndInvalidInputs() {
        XCTAssertTrue(MixWaveform.build(samples: [], sampleRate: 44_100, bins: 16).isEmpty)
        XCTAssertTrue(MixWaveform.build(samples: [0.5, -0.5], sampleRate: 0, bins: 16).isEmpty)
        XCTAssertTrue(MixWaveform.build(samples: [0.5, -0.5], sampleRate: 44_100, bins: 0).isEmpty)
    }

    func testPreviewBarsFromTrackAnalysisRespectWindowAndBounds() {
        let energy = (0..<100).map { idx in
            let time = Double(idx) * 0.1
            return EnergySample(time: time, energy: (40..<80).contains(idx) ? 0.8 : 0.1)
        }
        let lowEnergy = (0..<100).map { idx in
            let time = Double(idx) * 0.1
            return EnergySample(time: time, energy: (40..<80).contains(idx) ? 0.5 : 0.05)
        }
        let analysis = TrackAnalysis(
            trackId: "track-a",
            energyCurve: energy,
            lowEnergyCurve: lowEnergy
        )

        let bars = MixWaveform.previewBars(from: analysis, startTime: 4.0, duration: 4.0, bins: 24)
        XCTAssertEqual(bars.count, 24)
        XCTAssertTrue(bars.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertGreaterThan(bars.max() ?? 0, 0.5)

        let empty = TrackAnalysis(trackId: "empty")
        XCTAssertTrue(MixWaveform.previewBars(from: empty, startTime: 0, duration: 4.0, bins: 24).isEmpty)
    }
}
