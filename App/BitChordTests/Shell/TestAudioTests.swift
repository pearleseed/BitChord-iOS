import AVFoundation
import XCTest

final class TestAudioTests: XCTestCase {
    func testRepeatedTonesHaveIndependentFilesAndRespectDurationAndFormat() throws {
        let first = try TestAudio.tone(seconds: 1, in: makeTemporaryDirectory(self), name: "tone")
        let directory = makeTemporaryDirectory(self)
        let second = try TestAudio.tone(seconds: 1, in: directory, name: "tone")
        XCTAssertNotEqual(first, second)
        let original = try Data(contentsOf: second)
        try Data([0]).write(to: first)
        XCTAssertEqual(try Data(contentsOf: second), original)

        let third = try TestAudio.tone(seconds: 1, in: directory, name: "again")
        XCTAssertEqual(try Data(contentsOf: third), original)
        let longer = try TestAudio.tone(seconds: 1.5, in: directory, name: "longer")
        let wav = try TestAudio.tone(seconds: 1, format: .wav, in: directory, name: "tone")
        for (url, seconds, format) in [
            (second, 1.0, kAudioFormatMPEG4AAC), (longer, 1.5, kAudioFormatMPEG4AAC),
            (wav, 1.0, kAudioFormatLinearPCM)
        ] {
            let audio = try AVAudioFile(forReading: url)
            XCTAssertEqual(audio.fileFormat.streamDescription.pointee.mFormatID, format)
            XCTAssertEqual(Double(audio.length) / audio.fileFormat.sampleRate, seconds, accuracy: 0.05)
        }
    }
}
