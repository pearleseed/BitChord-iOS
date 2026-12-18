import Foundation
import os

#if canImport(UIKit)
    import UIKit
#endif

/// Observes system memory warnings on UIKit platforms and notifies a handler so caches can evict
/// recoverable buffers cleanly before jetsam termination.
public final class MemoryWarningObserver: @unchecked Sendable {
    private final class TokenBox: @unchecked Sendable {
        let token: NSObjectProtocol?

        init(token: NSObjectProtocol?) {
            self.token = token
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    private let handler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    private let tokenBox: TokenBox

    public init(_ onWarning: (@Sendable () -> Void)? = nil) {
        if let onWarning {
            handler.withLock { $0 = onWarning }
        }
        #if canImport(UIKit)
            let handlerLock = handler
            let token = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { _ in
                let callback = handlerLock.withLock { $0 }
                callback?()
            }
            self.tokenBox = TokenBox(token: token)
        #else
            self.tokenBox = TokenBox(token: nil)
        #endif
    }

    public func setHandler(_ onWarning: @escaping @Sendable () -> Void) {
        handler.withLock { $0 = onWarning }
    }
}
