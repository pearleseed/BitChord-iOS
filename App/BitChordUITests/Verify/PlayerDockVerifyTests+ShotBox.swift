import XCTest

/// Screenshots taken from a second thread while the finger is held, since a held press blocks the
/// test's own.
///
/// SAFETY: Shared shots array and stop flag are synchronized by `lock`.
final class ShotBox: @unchecked Sendable {
    private let lock = NSLock()
    var shots: [XCUIScreenshot] = []
    var stopped = false

    func sample(everyMilliseconds interval: Int, after delay: Int, upTo count: Int) {
        Task.detached { [self] in
            try? await Task.sleep(for: .milliseconds(delay))
            while !isStopped, taken < count {
                let shot = await MainActor.run { XCUIScreen.main.screenshot() }
                append(shot)
                try? await Task.sleep(for: .milliseconds(interval))
            }
        }
    }

    private func append(_ shot: XCUIScreenshot) {
        lock.lock()
        shots.append(shot)
        lock.unlock()
    }

    func stop() -> [XCUIScreenshot] {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        return shots
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
    private var taken: Int {
        lock.lock()
        defer { lock.unlock() }
        return shots.count
    }
}
