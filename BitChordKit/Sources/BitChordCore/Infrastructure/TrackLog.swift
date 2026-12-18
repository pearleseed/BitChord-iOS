import Foundation
import os

// Ports data/TrackLog.kt.

/// The app's own record of how each track came to be playing, as text a user can paste ("Copy
/// log" in the player).
///
/// Diagnosing why a track played from the wrong source, at the wrong bitrate, or not at all used to
/// mean reading the system log, and the answer is usually in a few seconds that scrolled past before
/// anyone noticed. This keeps those lines, in memory, bounded by size.
///
/// **What to log here:** only the paths that decide how a track plays — the resolver, the source
/// ladder, the cache and the player. Not feeds, artwork, lyrics or the library (use ``DebugLog``):
/// a paste that includes everything is one nobody reads to the end of.
///
/// **Whose line is it.** Every line is filed against the track it is about, because a track's work
/// happens nowhere near the moment it plays: it is resolved while the one before it plays, and the
/// first seconds of every track are spent resolving the next. Wrap a track's work in
/// ``about(_:operation:)`` (a task-local, so it follows every child task) instead of threading ids
/// through every layer:
///
/// ```swift
/// try await TrackLog.about(song.videoId) { try await resolver.resolveStream(for: song, request: r) }
/// ```
///
/// Lines are mirrored to `os.Logger` (subsystem `com.music.bitchord`, the given category) in debug
/// builds, and every line of ``shared`` goes to the log file in every build (``DiagnosticLog``).
public final class TrackLog: Sendable {
    public enum Level: Character, Sendable {
        case debug = "D"
        case info = "I"
        case warning = "W"
        case error = "E"
    }

    public struct Line: Hashable, Sendable {
        public let timestamp: Date
        public let level: Level
        public let text: String
        /// The video id this line is about, or nil for lines about nothing in particular.
        public let track: String?
    }

    private static let sharedInstance = TrackLog(writesDiagnosticLog: true)

    /// Task-scoped override so parallel tests can isolate `TrackLog.shared` cleanly.
    @TaskLocal public static var current: TrackLog?

    /// The instance the static helpers write to.
    public static var shared: TrackLog { current ?? sharedInstance }

    /// The track whose work the current task is doing, if any. Set with ``about(_:operation:)``.
    @TaskLocal public static var currentTrack: String?

    /// Total characters held. Bounded by size rather than line count: one line carrying a search
    /// response is worth hundreds of ordinary ones.
    public let maxHeldCharacters: Int
    /// Enough for a stack trace or a response's opening; not a catalogue page.
    public let maxLineCharacters: Int
    /// How far back of a track's start to reach when nothing was ever filed against it (a track
    /// served whole from the disk cache, or the one a cold start resumes on).
    public let leadIn: TimeInterval

    private struct State: Sendable {
        var lines: [Line] = []
        var held = 0
        var startedAt: [String: Date] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let maxRemembered = 32
    private let now: @Sendable () -> Date
    /// Only the app's own instance writes the log file; the ones tests build must not.
    private let writesDiagnosticLog: Bool

    public init(
        maxHeldCharacters: Int = 512_000,
        maxLineCharacters: Int = 2_000,
        leadIn: TimeInterval = 20,
        writesDiagnosticLog: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.writesDiagnosticLog = writesDiagnosticLog
        self.maxHeldCharacters = maxHeldCharacters
        self.maxLineCharacters = maxLineCharacters
        self.leadIn = leadIn
        self.now = now
    }

    // MARK: Writing

    /// Runs `operation` with every line it logs (including from child tasks) filed against `id`.
    nonisolated(nonsending) public static func about<T>(
        _ id: String?,
        operation: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        try await $currentTrack.withValue(id, operation: operation)
    }

    public static func d(_ category: String, _ message: String, about: String? = currentTrack) {
        shared.log(.debug, category, message, about: about)
    }

    public static func i(_ category: String, _ message: String, about: String? = currentTrack) {
        shared.log(.info, category, message, about: about)
    }

    public static func w(_ category: String, _ message: String, error: Error? = nil, about: String? = currentTrack) {
        shared.log(.warning, category, DebugLog.describe(message, error), about: about)
    }

    public static func e(_ category: String, _ message: String, error: Error? = nil, about: String? = currentTrack) {
        shared.log(.error, category, DebugLog.describe(message, error), about: about)
    }

    /// Records a line (and mirrors it to os.Logger in debug builds and, for ``shared``, to the log file).
    public func log(_ level: Level, _ category: String, _ message: String, about: String? = TrackLog.currentTrack) {
        let scrubbed = DiagnosticLog.scrub(message)
        #if DEBUG
            let logger = BitChordLogging.logger(category)
            switch level {
            case .debug: logger.debug("\(scrubbed, privacy: .private)")
            case .info: logger.info("\(scrubbed, privacy: .private)")
            case .warning: logger.warning("\(scrubbed, privacy: .private)")
            case .error: logger.error("\(scrubbed, privacy: .private)")
            }
        #endif
        if writesDiagnosticLog {
            DiagnosticLog.shared.record(level, category: category, track: about, message: scrubbed)
        }
        let text = DiagnosticLog.cap(scrubbed, to: maxLineCharacters)
        let line = Line(timestamp: now(), level: level, text: text, track: about)
        state.withLock { state in
            state.lines.append(line)
            state.held += text.count
            var drop = 0
            while state.held > maxHeldCharacters, drop < state.lines.count {
                state.held -= state.lines[drop].text.count
                drop += 1
            }
            if drop > 0 { state.lines.removeFirst(drop) }
        }
    }

    /// Whole milliseconds since `start`: the unit every timing in this log is written in.
    public static func ms(since start: ContinuousClock.Instant) -> Int64 {
        let elapsed = ContinuousClock.now - start
        return elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    }

    /// Notes that `videoId` became the current track: a floor for tracks with no lines of their own.
    public func trackStarted(_ videoId: String) {
        let timestamp = now()
        state.withLock { state in
            // Only the oldest goes: emptying the map would forget the start of every track the
            // listener has just heard, and each of those logs would fall back to "everything held".
            if state.startedAt.count >= maxRemembered, state.startedAt[videoId] == nil,
                let oldest = state.startedAt.min(by: { $0.value < $1.value })?.key
            {
                state.startedAt[oldest] = nil
            }
            state.startedAt[videoId] = timestamp
        }
    }

    /// See ``trackStarted(_:)``.
    public static func trackStarted(_ videoId: String) { shared.trackStarted(videoId) }

    // MARK: Reading

    /// Every line held, oldest first.
    public var heldLines: [Line] { state.withLock { $0.lines } }

    public func clear() {
        state.withLock { state in
            state.lines.removeAll()
            state.held = 0
            state.startedAt.removeAll()
        }
    }

    /// The log for `song`: the lines about that track plus the ones about nothing in particular,
    /// from where its own story starts (its first line, or its start minus ``leadIn``, whichever is
    /// earlier). Lines about other tracks in that stretch are left out and counted in the header —
    /// the difference between "nothing happened" and "nothing happened *to this track*".
    ///
    /// - Parameter context: extra header lines only the caller knows, e.g. what the player reports
    ///   it is playing ("playing: flac · 24-bit · 96000 Hz") and the source settings in force.
    public func forTrack(_ song: Song, context: [String] = []) -> String {
        let (snapshot, started) = state.withLock { ($0.lines, $0.startedAt[song.videoId]) }
        let candidates = [
            snapshot.first(where: { $0.track == song.videoId })?.timestamp,
            started?.addingTimeInterval(-leadIn)
        ].compactMap { $0 }
        let from = candidates.min()
        let since = snapshot.filter { from == nil || $0.timestamp >= from! }
        let window = since.filter { $0.track == nil || $0.track == song.videoId }
        let elsewhere = since.count - window.count

        var out = "BitChord log — \(song.title) — \(song.artist)\n"
        out += "id=\(song.videoId) duration=\(song.durationText ?? "?") album=\(song.albumName ?? "?")\n"
        for line in context { out += line + "\n" }
        let windowStart = from.map(Self.clock) ?? "everything held"
        out +=
            "window: \(windowStart) → \(Self.clock(now())) (\(window.count) lines"
            + (elsewhere > 0 ? ", \(elsewhere) for other tracks left out)\n" : ")\n")
        out += "build: \(Self.buildDescription())\n"
        out += "device: \(Self.deviceDescription())\n"
        out += "\n"
        for line in window {
            out += "\(Self.clock(line.timestamp)) \(line.level.rawValue) \(line.text)\n"
        }
        return out
    }

    // MARK: Header helpers

    /// `HH:mm:ss.SSS` in the device's time zone without allocating a `DateFormatter`.
    static func clock(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0
        let millis = min(999, max(0, (components.nanosecond ?? 0) / 1_000_000))
        func twoDigits(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        let msString: String
        if millis < 10 {
            msString = "00\(millis)"
        } else if millis < 100 {
            msString = "0\(millis)"
        } else {
            msString = "\(millis)"
        }
        return "\(twoDigits(hour)):\(twoDigits(minute)):\(twoDigits(second)).\(msString)"
    }

    static func buildDescription() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        #if DEBUG
            let type = "debug"
        #else
            let type = "release"
        #endif
        return "\(version) (\(build), \(type))"
    }

    static func deviceDescription() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw in
            String(repairingUTF8: raw.prefix(while: { $0 != 0 }))
        }
        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
        return "\(machine), \(operatingSystem)"
    }
}
