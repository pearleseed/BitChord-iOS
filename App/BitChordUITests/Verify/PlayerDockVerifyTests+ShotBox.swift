import XCTest

/// Screenshots taken from a second thread while the finger is held, since a held press blocks the
/// test's own.
final class ShotBox: @unchecked Sendable {
    private let lock = NSLock()
    var shots: [XCUIScreenshot] = []
    var stopped = false

    func sample(everyMilliseconds interval: Int, after delay: Int, upTo count: Int) {
        DispatchQueue.global().async { [self] in
            Thread.sleep(forTimeInterval: Double(delay) / 1000)
            while !isStopped, taken < count {
                let shot = XCUIScreen.main.screenshot()
                lock.lock()
                shots.append(shot)
                lock.unlock()
                Thread.sleep(forTimeInterval: Double(interval) / 1000)
            }
        }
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
