import BitChordCore
import Foundation

extension HTTPAudioSource {

    // MARK: Resolving

    func currentStream() async throws -> ResolvedStream {
        let state: (stream: ResolvedStream?, task: Task<ResolvedStream, Error>?) = lockedState.withLock { state in
            if let current = state.current, resolver == nil || !current.isExpired() { return (current, nil) }
            return (nil, startResolve(in: &state))
        }
        if let stream = state.stream { return stream }
        return try await finishResolve(state.task!)
    }

    /// Re-mints the URL after `url` was refused, unless someone already has.
    func refresh(replacing url: URL) async throws -> ResolvedStream {
        let task: Task<ResolvedStream, Error> = lockedState.withLock { state in
            if let current = state.current, current.url != url, state.resolving == nil { return Task { current } }
            return startResolve(in: &state)
        }
        return try await finishResolve(task)
    }

    /// Must be called with `lockedState` held.
    private func startResolve(in state: inout State) -> Task<ResolvedStream, Error> {
        if let resolving = state.resolving { return resolving }
        guard let resolver else {
            let stale = state.current
            return Task {
                guard let stale else { throw AudioCacheError.badResponse("no stream and no resolver") }
                return stale
            }
        }
        let task = Task { try await resolver() }
        state.resolving = task
        return task
    }

    private func finishResolve(_ task: Task<ResolvedStream, Error>) async throws -> ResolvedStream {
        do {
            let stream = try await task.value
            let length = stream.contentLength ?? Self.declaredLength(of: stream.url)
            let (known, expected): (Int64?, Int64?) = lockedState.withLock { state in
                if state.resolving == task { state.resolving = nil }
                state.current = stream
                if state.knownLength == nil { state.knownLength = length }
                return (state.knownLength, state.expectedLength)
            }
            if let expected, let length, expected != length {
                throw AudioCacheError.contentChanged(key: nil, expected: expected, actual: length)
            }
            if let known, let length, known != length {
                throw AudioCacheError.contentChanged(key: nil, expected: known, actual: length)
            }
            return stream
        } catch {
            lockedState.withLock { if $0.resolving == task { $0.resolving = nil } }
            throw error
        }
    }

    // MARK: HTTP plumbing

    public enum Event {
        case response(HTTPURLResponse)
        case data(Data)
    }

    /// The request's response and body as they arrive, so a range can be handed on before it has
    /// finished downloading. Ending iteration cancels the request.
    public static func events(for request: URLRequest, session: URLSession) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = session.dataTask(with: request)
            task.delegate = EventDelegate(continuation)
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
    }

    private final class EventDelegate: NSObject, URLSessionDataDelegate, Sendable {
        let continuation: AsyncThrowingStream<Event, Error>.Continuation

        init(_ continuation: AsyncThrowingStream<Event, Error>.Continuation) {
            self.continuation = continuation
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                continuation.finish(throwing: AudioCacheError.badResponse("not an HTTP response"))
                completionHandler(.cancel)
                return
            }
            continuation.yield(.response(http))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            continuation.yield(.data(data))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    /// `bytes 0-1023/5000` → (0, 1023, 5000); total is nil for `*`.
    public static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64?)? {
        BitChordHTTP.parseContentRange(header).map { ($0.start, $0.end, $0.total) }
    }

    static func queryValue(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}
