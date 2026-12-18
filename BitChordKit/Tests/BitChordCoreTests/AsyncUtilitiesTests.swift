import BitChordCore
import BitChordTestSupport
import XCTest
import os

final class AsyncUtilitiesTests: XCTestCase {
    private struct CustomTimeoutError: Error, Equatable {}

    private func waitForCancelFlag(_ cancelled: OSAllocatedUnfairLock<Bool>) async -> Bool {
        await eventually(timeout: .seconds(1)) { cancelled.withLock { $0 } }
    }

    func testOneShotContinuationResumesAfterWait() async {
        let once = OneShotContinuation<Int>()
        Task {
            await Task.yield()
            once.resume(returning: 42)
            once.resume(returning: 99)
        }
        let value = await withCheckedContinuation { continuation in
            once.wait(continuation)
        }
        XCTAssertEqual(value, 42)
    }

    func testOneShotContinuationResumesBeforeWait() async {
        let once = OneShotContinuation<String>()
        once.resume(returning: "first")
        once.resume(returning: "second")
        let value = await withCheckedContinuation { continuation in
            once.wait(continuation)
        }
        XCTAssertEqual(value, "first")
    }

    func testOneShotContinuationIgnoresSecondResumeEvenWhenFirstIsNilOptional() async {
        let once = OneShotContinuation<Int?>()
        once.resume(returning: nil)
        once.resume(returning: 42)
        let value = await withCheckedContinuation { continuation in
            once.wait(continuation)
        }
        XCTAssertNil(value)
    }

    func testWithDeadlineReturnsEarlyAndDoesNotWaitFullDuration() async {
        let start = ContinuousClock.now
        let value = await withDeadline(.seconds(10)) {
            "fast"
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertEqual(value, "fast")
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testWithDeadlineCancelsWorkOnTimeoutAndReturnsNilPromptly() async {
        let workCancelled = OSAllocatedUnfairLock(initialState: false)
        let unblockWork = OSAllocatedUnfairLock(initialState: false)
        let start = ContinuousClock.now

        let value: Int? = await withDeadline(.milliseconds(50)) {
            await withTaskCancellationHandler {
                while !unblockWork.withLock({ $0 }), !Task.isCancelled {
                    try? await AsyncSignal().wait(timeout: .seconds(5))
                }
                return 7
            } onCancel: {
                workCancelled.withLock { $0 = true }
            }
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertNil(value)
        XCTAssertLessThan(elapsed, .seconds(1))
        let didCancel = await waitForCancelFlag(workCancelled)
        unblockWork.withLock { $0 = true }
        XCTAssertTrue(didCancel)
    }

    func testWithDeadlinePropagatesParentCancellation() async {
        let workCancelled = OSAllocatedUnfairLock(initialState: false)
        let entered = AsyncSignal()
        let task = Task<Int?, Never> {
            await withDeadline(.seconds(10)) {
                await withTaskCancellationHandler {
                    await entered.signal()
                    try? await AsyncSignal().wait(timeout: .seconds(10))
                    return 123
                } onCancel: {
                    workCancelled.withLock { $0 = true }
                }
            }
        }
        try? await entered.wait()
        task.cancel()
        let value = await task.value
        XCTAssertNil(value)
        let didCancel = await waitForCancelFlag(workCancelled)
        XCTAssertTrue(didCancel)
    }

    func testThrowingWithDeadlineReturnsValueAndDefaultTimeoutAndCustomTimeout() async throws {
        let quick: Int = try await withDeadline(5.0) { 11 }
        XCTAssertEqual(quick, 11)

        do {
            let _: Int = try await withDeadline(0.05) {
                try await AsyncSignal().wait(timeout: .seconds(5))
                return 1
            }
            XCTFail("Expected URLError(.timedOut)")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }

        do {
            let makeTimeout: @Sendable () -> any Error = { CustomTimeoutError() }
            let _: Int = try await withDeadline(0.05, timeoutError: makeTimeout) {
                try await AsyncSignal().wait(timeout: .seconds(5))
                return 1
            }
            XCTFail("Expected CustomTimeoutError")
        } catch let error as CustomTimeoutError {
            XCTAssertEqual(error, CustomTimeoutError())
        }
    }

    func testThrowingWithDeadlinePropagatesParentCancellation() async {
        let entered = AsyncSignal()
        let task = Task<Int, Error> {
            try await withDeadline(10.0) {
                await entered.signal()
                try await AsyncSignal().wait(timeout: .seconds(10))
                return 1
            }
        }
        try? await entered.wait()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAwaitUnlessCancelledOptionalDoesNotCancelSharedTask() async {
        let finished = OSAllocatedUnfairLock(initialState: false)
        let release = AsyncSignal()
        let shared = Task<String?, Never> {
            try? await release.wait()
            finished.withLock { $0 = true }
            return Task.isCancelled ? nil : "shared"
        }

        let waiterStarted = AsyncSignal()
        let waiter = Task<String?, Never> {
            await waiterStarted.signal()
            return await awaitUnlessCancelled(shared)
        }
        try? await waiterStarted.wait()
        await Task.yield()
        waiter.cancel()
        let waiterValue = await waiter.value
        XCTAssertNil(waiterValue)

        await release.signal()
        let sharedValue = await shared.value
        XCTAssertEqual(sharedValue, "shared")
        XCTAssertTrue(finished.withLock { $0 })
    }

    func testAwaitUnlessCancelledResultDoesNotCancelSharedTask() async throws {
        let normalShared = Task<Result<Int, Error>, Never> {
            .success(55)
        }
        let normalValue = try await awaitUnlessCancelled(normalShared)
        XCTAssertEqual(normalValue, 55)

        let failingShared = Task<Result<Int, Error>, Never> {
            .failure(CustomTimeoutError())
        }
        do {
            _ = try await awaitUnlessCancelled(failingShared)
            XCTFail("Expected CustomTimeoutError")
        } catch let error as CustomTimeoutError {
            XCTAssertEqual(error, CustomTimeoutError())
        }

        let release = AsyncSignal()
        let slowShared = Task<Result<Int, Error>, Never> {
            try? await release.wait()
            return Task.isCancelled ? .failure(CancellationError()) : .success(77)
        }
        let waiterStarted = AsyncSignal()
        let waiter = Task<Int, Error> {
            await waiterStarted.signal()
            return try await awaitUnlessCancelled(slowShared)
        }
        try? await waiterStarted.wait()
        await Task.yield()
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        }

        await release.signal()
        let sharedResult = try await slowShared.value.get()
        XCTAssertEqual(sharedResult, 77)
    }
}
