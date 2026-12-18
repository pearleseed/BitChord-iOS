import BitChordCore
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
            try? await SyncSignal().wait()
            return 7
        }
        XCTAssertNil(value)
    }

    func testAnswersNilWhenTheCallerIsCancelled() async {
        let entered = AppAsyncSignal()
        let caller = Task {
            await withDeadline(.seconds(30)) { () async -> Int? in
                await entered.signal()
                try? await SyncSignal().wait()
                return 7
            }
        }
        await entered.wait()
        caller.cancel()
        let value = await caller.value
        XCTAssertNil(value)
    }
}
