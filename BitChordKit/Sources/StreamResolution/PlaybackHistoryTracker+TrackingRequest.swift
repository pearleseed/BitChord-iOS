import BitChordCore
import Foundation

extension PlaybackHistoryTracker {

    static func trackingRequest(
        videoId: String, signatureTimestamp: Int, auth: StreamAuthSession, visitorData: String?,
        language: String, now: Date
    ) throws -> URLRequest {
        let version = auth.webRemixClientVersion ?? fallbackWebRemixVersion
        var client: [String: Any] = ["clientName": "WEB_REMIX", "clientVersion": version, "hl": language, "gl": "US"]
        if let visitorData { client["visitorData"] = visitorData }
        var user: [String: Any] = ["lockedSafetyMode": false]
        // Only ever a value from a signed-in shell: Google answers one it cannot tie to the
        // cookie with 401.
        if let dataSyncId = auth.dataSyncId, !dataSyncId.isEmpty { user["onBehalfOfUser"] = dataSyncId }
        let body: [String: Any] = [
            "context": ["client": client, "user": user, "request": ["useSsl": true]] as [String: Any],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            // Real clients always describe where playback is happening; the tracking block is
            // scoped to it.
            "playbackContext": [
                "contentPlaybackContext": [
                    "html5Preference": "HTML5_PREF_WANTS",
                    "referer": "\(musicOrigin)/watch?v=\(videoId)",
                    "signatureTimestamp": signatureTimestamp
                ] as [String: Any]
            ]
        ]
        var components = URLComponents(string: "\(musicOrigin)/youtubei/v1/player")!
        components.queryItems = [
            URLQueryItem(name: "prettyPrint", value: "false"), URLQueryItem(name: "hl", value: language)
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            language == "en" ? "en-US,en;q=0.9" : "\(language),en-US;q=0.8,en;q=0.7",
            forHTTPHeaderField: "Accept-Language")
        request.setValue(musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(StreamPlayerClient.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(webRemixClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        for (name, value) in auth.headers(origin: musicOrigin, now: now) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Shared shape of the s.youtube.com stats pings. No `el`: the base URL already carries
    /// `el=detailpage`, and a repeated parameter is an ambiguous request, not a stronger one.
    func pingStats(
        _ baseURL: URL, cpn: String, auth: StreamAuthSession, visitorData: String?, extras: [URLQueryItem]
    ) async throws -> Int {
        let request = Self.statsRequest(
            baseURL, cpn: cpn, auth: auth, visitorData: visitorData, extras: extras, now: now()
        )
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    static func statsRequest(
        _ baseURL: URL, cpn: String, auth: StreamAuthSession, visitorData: String?, extras: [URLQueryItem], now: Date
    ) -> URLRequest {
        let version = auth.webRemixClientVersion ?? fallbackWebRemixVersion
        // What the web client says about itself; the pings are weighted by how much they look
        // like a real session.
        let items =
            [
                URLQueryItem(name: "ver", value: "2"),
                URLQueryItem(name: "c", value: "WEB_REMIX"),
                URLQueryItem(name: "cver", value: version),
                URLQueryItem(name: "cpn", value: cpn),
                URLQueryItem(name: "cplayer", value: "UNIPLAYER"),
                URLQueryItem(name: "cbr", value: "Chrome"),
                URLQueryItem(name: "cbrver", value: "141.0.0.0"),
                URLQueryItem(name: "cos", value: "Windows"),
                URLQueryItem(name: "cosver", value: "10.0"),
                URLQueryItem(name: "hl", value: "en_US"),
                URLQueryItem(name: "cr", value: "US")
            ] + extras
        var request = URLRequest(url: appending(items, to: baseURL))
        request.timeoutInterval = 15
        statsHeaders(&request, auth: auth, visitorData: visitorData, now: now)
        return request
    }

    /// The three headers the tracking block asks for by name — USER_AUTH, VISITOR_ID and
    /// PLUS_PAGE_ID. Sending fewer is what makes a ping land somewhere other than the
    /// listener's own history.
    func statsHeaders(_ request: inout URLRequest, auth: StreamAuthSession, visitorData: String?) {
        Self.statsHeaders(&request, auth: auth, visitorData: visitorData, now: now())
    }

    static func statsHeaders(_ request: inout URLRequest, auth: StreamAuthSession, visitorData: String?, now: Date) {
        request.setValue(musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(StreamPlayerClient.webUserAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        for (name, value) in auth.headers(origin: musicOrigin, now: now) {
            request.setValue(value, forHTTPHeaderField: name)
        }
    }

    /// `url` with `items` appended (kept even when a name repeats, as the Kotlin's `parameter()` did).
    static func appending(_ items: [URLQueryItem], to url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var existing = components.percentEncodedQueryItems ?? []
        for item in items {
            let value = item.value?.addingPercentEncoding(withAllowedCharacters: .streamQueryValueAllowed)
            existing.append(URLQueryItem(name: item.name, value: value))
        }
        components.percentEncodedQueryItems = existing
        return components.url ?? url
    }
}

/// A FIFO async lock: one body at a time, in arrival order. Android's `Mutex` around session
/// hand-over and pings; an actor alone would interleave them at every `await`.
///
/// Waiting is cancellable (Android's `Mutex.withLock` is too): a task cancelled while queued
/// is dequeued and throws `CancellationError` instead of leaking a waiter that `run` and
/// `waitUntilIdle` hang on.
final class SerialGate: @unchecked Sendable {
    private final class Ticket {
        var continuation: CheckedContinuation<Void, Error>?
        var granted = false
        var cancelled = false
    }

    private let lock = NSLock()
    private var busy = false
    private var waiters: [Ticket] = []

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async throws {
        let ticket = Ticket()
        let immediate: Bool = lock.withLock {
            if busy {
                waiters.append(ticket)
                return false
            }
            busy = true
            return true
        }
        guard !immediate else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // `release` may have dequeued this ticket between the enqueue above and now
                // (`granted`), and `onCancel` may already have fired (`cancelled`, when the
                // task was cancelled before it parked — the handler runs once and never again).
                // Either way the grant is already decided and the continuation resumes at once.
                enum Decision { case resume, resumeThrowing, park }
                let decision: Decision = lock.withLock {
                    if ticket.cancelled { return .resumeThrowing }
                    if ticket.granted { return .resume }
                    ticket.continuation = continuation
                    return .park
                }
                switch decision {
                case .resume: continuation.resume()
                case .resumeThrowing: continuation.resume(throwing: CancellationError())
                case .park: break
                }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
                // Already granted: `release` owns the resume. Already cancelled: the parker
                // resumes itself. Otherwise dequeue so nobody ever resumes it, and resume
                // here with cancellation.
                if ticket.granted || ticket.cancelled { return nil }
                ticket.cancelled = true
                waiters.removeAll { $0 === ticket }
                let pending = ticket.continuation
                ticket.continuation = nil
                return pending
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    private func release() {
        let next: CheckedContinuation<Void, Error>? = lock.withLock {
            while !waiters.isEmpty {
                let ticket = waiters.removeFirst()
                ticket.granted = true
                // Not yet parked in its continuation: `acquire` resumes it from the grant.
                guard let continuation = ticket.continuation else { return nil }
                ticket.continuation = nil
                return continuation
            }
            busy = false
            return nil
        }
        next?.resume()
    }
}
