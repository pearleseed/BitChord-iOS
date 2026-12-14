import XCTest

@testable import BitChord

final class DeadlineTests: XCTestCase {
    func testAnswersAtOnceWhenTheWorkBeatsTheDeadline() async {
        let started = ContinuousClock.now
        let value = await withDeadline(.seconds(30)) { 7 }
        XCTAssertEqual(value, 7)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    func testAnswersNilAtTheDeadlineWhateverTheWorkIsDoing() async {
        let value = await withDeadline(.milliseconds(100)) { () async -> Int? in
            try? await Task.sleep(for: .seconds(30))
            return 7
        }
        XCTAssertNil(value)
    }

    func testAnswersNilWhenTheCallerIsCancelled() async {
        let caller = Task {
            await withDeadline(.seconds(30)) { () async -> Int? in
                try? await Task.sleep(for: .seconds(30))
                return 7
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        caller.cancel()
        let value = await caller.value
        XCTAssertNil(value)
    }
}
