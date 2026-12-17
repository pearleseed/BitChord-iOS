import BitChordCore
import NetworkLibrary
import PlaybackPolicy
import Sources
import XCTest

@testable import BitChord

@MainActor
private final class FakeCastReceiverTransport: CastReceiverTransport {
    enum Event: Equatable {
        case startDiscovery
        case cancelDiscovery
        case load(CastMediaPayload, autoplay: Bool)
        case seek(TimeInterval)
        case setPlaying(Bool)
        case disconnect
    }

    private(set) var events: [Event] = []

    var loadedPayloads: [(payload: CastMediaPayload, autoplay: Bool)] {
        events.compactMap {
            if case .load(let payload, let autoplay) = $0 { return (payload, autoplay) }
            return nil
        }
    }

    var seekPositions: [TimeInterval] {
        events.compactMap {
            if case .seek(let position) = $0 { return position }
            return nil
        }
    }

    var setPlayingCalls: [Bool] {
        events.compactMap {
            if case .setPlaying(let playing) = $0 { return playing }
            return nil
        }
    }

    var startDiscoveryCount: Int { events.filter { $0 == .startDiscovery }.count }
    var cancelDiscoveryCount: Int { events.filter { $0 == .cancelDiscovery }.count }
    var disconnectCount: Int { events.filter { $0 == .disconnect }.count }

    func startDiscovery() { events.append(.startDiscovery) }
    func cancelDiscovery() { events.append(.cancelDiscovery) }
    func load(_ payload: CastMediaPayload, autoplay: Bool) { events.append(.load(payload, autoplay: autoplay)) }
    func seek(to position: TimeInterval) { events.append(.seek(position)) }
    func setPlaying(_ isPlaying: Bool) { events.append(.setPlaying(isPlaying)) }
    func disconnect() { events.append(.disconnect) }
}

/// T49: isolated Google Cast receiver feasibility evaluation with T02 (`AudioOutputStatus`) as
/// control. Keeps `ReceiverEligibility.featureEnabled == false` and tests fake-receiver handoff,
/// ineligible track rejection, queue transitions, and single-deck disconnect resume.
@MainActor
final class ReceiverEligibilityTests: XCTestCase {
    func testLocalContent() {
        XCTAssertEqual(ReceiverEligibility.sendable(local: true, requiresHeaders: false), false)
    }

    func testSendableTruthTable() {
        XCTAssertFalse(ReceiverEligibility.sendable(local: true, requiresHeaders: false))
        XCTAssertFalse(ReceiverEligibility.sendable(local: true, requiresHeaders: true))
        XCTAssertFalse(ReceiverEligibility.sendable(local: false, requiresHeaders: true))
        XCTAssertTrue(ReceiverEligibility.sendable(local: false, requiresHeaders: false))
    }

    func testEvaluateRejectsIneligibleSourcesAndAllowsCompatiblePublicStreams() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let validExpiry = now.addingTimeInterval(3_600)
        let publicURL = try XCTUnwrap(URL(string: "https://cdn.example/track.m4a"))
        let publicSong = Song(videoId: "pub-1", title: "Public Track", artist: "Artist")
        let publicStream = ResolvedStream(
            url: publicURL, origin: .addon, mimeType: "audio/mp4", expiresAt: validExpiry)

        // Local files & saved downloads
        var uriSong = publicSong
        uriSong.localUri = "file:///var/mobile/song.m4a"
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: uriSong, stream: publicStream, now: now),
            .init(isEligible: false, reason: .localFile))

        var pathSong = publicSong
        pathSong.localPath = "/var/mobile/song.m4a"
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: pathSong, stream: publicStream, now: now),
            .init(isEligible: false, reason: .localFile))

        let diskURL = try TestAudio.tone(seconds: 2, in: makeTemporaryDirectory(self), name: "disk-local")
        let diskSong = Song(videoId: diskURL.path(percentEncoded: false), title: "Disk", artist: "Artist")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: diskSong, stream: nil, now: now),
            .init(isEligible: false, reason: .localFile))

        let saved = SavedAudioFile(url: diskURL, isYouTubeOrigin: false)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: publicStream, savedFile: saved, now: now),
            .init(isEligible: false, reason: .localFile))

        let localOriginStream = ResolvedStream(url: publicURL, origin: .local, mimeType: "audio/mp4")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: localOriginStream, now: now),
            .init(isEligible: false, reason: .localFile))

        let fileSchemeStream = ResolvedStream(url: diskURL, origin: .addon, mimeType: "audio/mp4")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: fileSchemeStream, now: now),
            .init(isEligible: false, reason: .localFile))

        // Network shares (SMB & WebDAV)
        let smbSong = SmbConfig.songFor(host: "nas.local", share: "music", path: "album/track.flac")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: smbSong, stream: nil, now: now),
            .init(isEligible: false, reason: .networkShare))

        let webDavSong = WebDavConfig.songFor(fileUrl: "https://dav.example/music/track.flac")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: webDavSong, stream: publicStream, now: now),
            .init(isEligible: false, reason: .networkShare))

        let shareStream = ResolvedStream(url: publicURL, origin: .networkShare, mimeType: "audio/flac")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: shareStream, now: now),
            .init(isEligible: false, reason: .networkShare))
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: uriSong, stream: shareStream, now: now),
            .init(isEligible: false, reason: .localFile))

        // Private uploads
        let privateSong = Song(
            videoId: "priv-1", title: "Private", artist: "Artist", privateUploadOwner: "user-123")
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: privateSong, stream: publicStream, now: now),
            .init(isEligible: false, reason: .privateUpload))

        // Missing stream
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: nil, now: now),
            .init(isEligible: false, reason: .missingStream))

        // Custom resource loader (converted DASH -> bitchord-hls://)
        let dashPlaylistURL = SourceManifestFiles.playlistURL(for: URL(fileURLWithPath: "/tmp/converted.m3u8"))
        let dashStream = ResolvedStream(
            url: dashPlaylistURL, origin: .addon, mimeType: "application/x-mpegURL", expiresAt: validExpiry)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: dashStream, now: now),
            .init(isEligible: false, reason: .customResourceLoader))

        // Unsupported scheme
        let ftpURL = try XCTUnwrap(URL(string: "ftp://files.example/track.mp3"))
        let ftpStream = ResolvedStream(url: ftpURL, origin: .addon, mimeType: "audio/mpeg", expiresAt: validExpiry)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: ftpStream, now: now),
            .init(isEligible: false, reason: .unsupportedScheme))

        // Header-gated & URL-credentialed streams
        let headerStream = ResolvedStream(
            url: publicURL, origin: .addon, mimeType: "audio/mp4",
            headers: ["Authorization": "Bearer token"], expiresAt: validExpiry)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: headerStream, now: now),
            .init(isEligible: false, reason: .requiresHeaders))

        let credentialedURL = try XCTUnwrap(URL(string: "https://user:secret@cdn.example/track.m4a"))
        let credentialedStream = ResolvedStream(
            url: credentialedURL, origin: .addon, mimeType: "audio/mp4", expiresAt: validExpiry)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: credentialedStream, now: now),
            .init(isEligible: false, reason: .requiresHeaders))

        // Expired stream (past and within 60 s margin)
        let expiredStream = ResolvedStream(
            url: publicURL, origin: .youtube, mimeType: "audio/mp4",
            expiresAt: now.addingTimeInterval(30))
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: expiredStream, now: now),
            .init(isEligible: false, reason: .expiredStream))

        // Unsupported media types (DSF, DFF, DSD, MPD, non-audio)
        for badMime in ["audio/dsf", "audio/x-dsf", "audio/dff", "audio/dsd", "video/mp4", "application/dash+xml"] {
            let badStream = ResolvedStream(
                url: publicURL, origin: .addon, mimeType: badMime, expiresAt: validExpiry)
            XCTAssertEqual(
                ReceiverEligibility.evaluate(song: publicSong, stream: badStream, now: now),
                .init(isEligible: false, reason: .unsupportedMediaType),
                "Expected rejection for \(badMime)")
        }

        let dsfURL = try XCTUnwrap(URL(string: "https://cdn.example/track.dsf"))
        for mime in [nil, "audio/flac"] as [String?] {
            let mislabeledDsf = ResolvedStream(
                url: dsfURL, origin: .addon, mimeType: mime, expiresAt: validExpiry)
            XCTAssertEqual(
                ReceiverEligibility.evaluate(song: publicSong, stream: mislabeledDsf, now: now),
                .init(isEligible: false, reason: .unsupportedMediaType),
                "Expected rejection for .dsf with mime \(mime ?? "nil")")
        }

        let mpdURL = try XCTUnwrap(URL(string: "https://cdn.example/manifest.mpd"))
        let mislabeledMpd = ResolvedStream(
            url: mpdURL, origin: .addon, mimeType: "application/x-mpegURL", expiresAt: validExpiry)
        XCTAssertEqual(
            ReceiverEligibility.evaluate(song: publicSong, stream: mislabeledMpd, now: now),
            .init(isEligible: false, reason: .unsupportedMediaType))

        for codec in ["dsd", "dsd64"] {
            let dsdCodecStream = ResolvedStream(
                url: publicURL, origin: .addon, mimeType: "audio/flac",
                format: StreamFormat(codec: codec), expiresAt: validExpiry)
            XCTAssertEqual(
                ReceiverEligibility.evaluate(song: publicSong, stream: dsdCodecStream, now: now),
                .init(isEligible: false, reason: .unsupportedMediaType),
                "Expected rejection for codec \(codec)")
        }

        // Eligible public HTTP(S) audio and HLS types, including nil mimeType
        let allowedMimes: [String?] = [
            "audio/mp4",
            "audio/mp4; codecs=\"mp4a.40.2\"",
            "audio/mpeg",
            "audio/aac",
            "audio/flac",
            "audio/ogg",
            "audio/webm; codecs=\"opus\"",
            "application/x-mpegURL",
            "application/vnd.apple.mpegurl",
            nil
        ]
        for mime in allowedMimes {
            let stream = ResolvedStream(
                url: publicURL, origin: .youtube, mimeType: mime, expiresAt: validExpiry)
            XCTAssertEqual(
                ReceiverEligibility.evaluate(song: publicSong, stream: stream, now: now),
                .init(isEligible: true, reason: nil),
                "Expected eligible for \(mime ?? "nil")")
        }
    }

    func testDisabledByDefaultAndDiscoveryCancelPreservesRoutePlaybackAndQueue() async throws {
        XCTAssertFalse(ReceiverEligibility.featureEnabled)

        addTeardownBlock { @MainActor in
            AudioOutputStatus.shared.reset()
        }

        let harness = PlayerHarness(test: self)
        let trackA = try harness.song("castCtrlA", seconds: 12)
        let trackB = try harness.song("castCtrlB", seconds: 12)
        let publicStreamA = ResolvedStream(
            url: try XCTUnwrap(URL(string: "https://cdn.example/castCtrlA.m4a")),
            origin: .addon,
            mimeType: "audio/mp4")

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .airPlay, name: "Living Room HomePod", uid: "airplay-ctrl")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )

        harness.player.play([trackA, trackB], startAt: 0)
        await waitUntil("track A is playing") {
            harness.player.isPlaying && harness.player.currentSong?.videoId == trackA.videoId
        }
        harness.player.seek(to: 1.5)
        await waitUntil("playhead reaches 1.2s") {
            harness.player.isPlaying && harness.player.position >= 1.2
        }

        // Disabled-by-default session ignores all prototype actions.
        let disabledTransport = FakeCastReceiverTransport()
        let disabledSession = CastPrototypeSession(
            player: harness.player,
            transport: disabledTransport,
            resolveStream: { _ in publicStreamA }
        )
        XCTAssertFalse(disabledSession.isEnabled)
        disabledSession.beginDiscovery()
        disabledSession.connect(receiverName: "Cast Speaker")
        disabledSession.cancelDiscovery()
        disabledSession.seek(to: 5)
        disabledSession.advanceToNext()
        disabledSession.handleReceiverDisconnect()
        XCTAssertTrue(disabledTransport.events.isEmpty)
        XCTAssertFalse(disabledSession.isDiscovering)
        XCTAssertFalse(disabledSession.isConnected)
        XCTAssertTrue(harness.player.isPlaying)

        // Enabled experiment: starting then cancelling discovery leaves T02 route, playback, and queue untouched.
        let transport = FakeCastReceiverTransport()
        let session = CastPrototypeSession(
            player: harness.player,
            transport: transport,
            isEnabled: true,
            resolveStream: { _ in publicStreamA }
        )
        let positionBefore = harness.player.position
        let routeBefore = AudioOutputStatus.shared.current

        session.beginDiscovery()
        XCTAssertTrue(session.isDiscovering)
        XCTAssertEqual(transport.startDiscoveryCount, 1)
        XCTAssertEqual(AudioOutputStatus.shared.current, routeBefore)

        session.cancelDiscovery()
        XCTAssertFalse(session.isDiscovering)
        XCTAssertFalse(session.isConnected)
        XCTAssertEqual(transport.cancelDiscoveryCount, 1)
        XCTAssertTrue(transport.loadedPayloads.isEmpty)
        XCTAssertEqual(AudioOutputStatus.shared.current, routeBefore)
        XCTAssertEqual(AudioOutputStatus.shared.current.routeKind, .airPlay)
        XCTAssertEqual(AudioOutputStatus.shared.current.activeDeviceId, "airplay-ctrl")
        XCTAssertTrue(harness.player.playWhenReady)
        XCTAssertTrue(harness.player.isPlaying)
        XCTAssertGreaterThanOrEqual(harness.player.position, positionBefore - 0.1)
        XCTAssertEqual(harness.player.songs.map(\.videoId), [trackA.videoId, trackB.videoId])
        XCTAssertEqual(harness.player.currentIndex, 0)
    }

    func testEnabledHandOffPausesLocalDeckSendsPublicPayloadOnlyAndSupportsSeek() async throws {
        let harness = PlayerHarness(test: self)
        var songA = try harness.song("castPublicA", seconds: 12)
        songA.thumbnailUrl = "https://img.example/cover=w120-h120"
        let publicURL = try XCTUnwrap(URL(string: "https://cdn.example/castPublicA.m4a"))
        let streamA = ResolvedStream(
            url: publicURL,
            origin: .addon,
            mimeType: "audio/mp4",
            expiresAt: Date().addingTimeInterval(3_600))

        let transport = FakeCastReceiverTransport()
        let session = CastPrototypeSession(
            player: harness.player,
            transport: transport,
            isEnabled: true,
            resolveStream: { song in song.videoId == songA.videoId ? streamA : nil }
        )

        harness.player.play([songA])
        await waitUntil("song A is playing") { harness.player.isPlaying }
        harness.player.seek(to: 1.5)
        await waitUntil("song A reaches 1.2s") {
            harness.player.isPlaying && harness.player.position >= 1.2
        }

        session.connect(receiverName: "Living Room Speaker")
        XCTAssertTrue(session.isConnected)
        XCTAssertTrue(session.isRemotePlaying)
        XCTAssertEqual(session.activeReceiverName, "Living Room Speaker")
        XCTAssertNil(session.lastUnavailableReason)
        XCTAssertFalse(harness.player.playWhenReady, "Single active deck: local deck pauses on handoff")
        await waitUntil("local deck stops playing") { !harness.player.isPlaying }

        XCTAssertEqual(transport.loadedPayloads.count, 1)
        let loaded = try XCTUnwrap(transport.loadedPayloads.first)
        XCTAssertTrue(loaded.autoplay)
        XCTAssertEqual(loaded.payload.url, publicURL)
        XCTAssertEqual(loaded.payload.title, songA.title)
        XCTAssertEqual(loaded.payload.artist, songA.artist)
        XCTAssertEqual(loaded.payload.artworkURL, songA.artworkURL(at: ArtworkSize.player))
        XCTAssertEqual(loaded.payload.mimeType, "audio/mp4")
        XCTAssertGreaterThanOrEqual(loaded.payload.startPosition, 1.0)
        XCTAssertEqual(session.remotePosition, loaded.payload.startPosition, accuracy: 0.001)

        session.seek(to: 4.5)
        XCTAssertEqual(session.remotePosition, 4.5, accuracy: 0.001)
        XCTAssertEqual(transport.seekPositions, [4.5])
        XCTAssertFalse(harness.player.playWhenReady)

        // Private/local or credentialed artwork URLs are stripped from public payloads.
        var localArtSong = try harness.song("castLocalArt", seconds: 8)
        localArtSong.thumbnailUrl = "file:///var/mobile/cover.jpg"
        let localArtStream = ResolvedStream(url: publicURL, origin: .addon, mimeType: "audio/mp4")
        let artTransport = FakeCastReceiverTransport()
        let artSession = CastPrototypeSession(
            player: harness.player,
            transport: artTransport,
            isEnabled: true,
            resolveStream: { _ in localArtStream }
        )
        harness.player.play([localArtSong])
        await waitUntil("localArtSong is playing") {
            harness.player.isPlaying && harness.player.currentSong?.videoId == localArtSong.videoId
        }
        artSession.connect(receiverName: "Art Speaker")
        XCTAssertNil(artTransport.loadedPayloads.first?.payload.artworkURL)
    }

    func testIneligibleTrackRefusesHandOffWithoutInterruptingPhonePlayback() async throws {
        let harness = PlayerHarness(test: self)
        let dir = makeTemporaryDirectory(self)
        let localFile = try TestAudio.tone(seconds: 8, in: dir, name: "phone-only")
        let localSong = Song(
            videoId: "phone-only",
            title: "Phone Only",
            artist: "Artist",
            durationText: "0:08",
            localUri: localFile.absoluteString
        )

        let transport = FakeCastReceiverTransport()
        let session = CastPrototypeSession(
            player: harness.player,
            transport: transport,
            isEnabled: true,
            resolveStream: { _ in nil }
        )

        harness.player.play([localSong])
        await waitUntil("local song plays on phone") { harness.player.isPlaying }

        session.connect(receiverName: "Living Room Speaker")
        XCTAssertFalse(session.isConnected)
        XCTAssertFalse(session.isRemotePlaying)
        XCTAssertNil(session.activeReceiverName)
        XCTAssertEqual(session.lastUnavailableReason, .localFile)
        XCTAssertTrue(transport.loadedPayloads.isEmpty)
        XCTAssertTrue(harness.player.playWhenReady)
        XCTAssertTrue(harness.player.isPlaying)
    }

    func testQueueTransitionFromEligibleToIneligibleRejectsAndHandsBackToPhone() async throws {
        let harness = PlayerHarness(test: self)
        let dir = makeTemporaryDirectory(self)
        let songA = try harness.song("queueA", seconds: 10)
        let localBFile = try TestAudio.tone(seconds: 10, in: dir, name: "queueLocalB")
        let songB = Song(
            videoId: "queueLocalB",
            title: "Local B",
            artist: "Artist B",
            durationText: "0:10",
            localUri: localBFile.absoluteString
        )
        let songC = try harness.song("queueHeaderC", seconds: 10)

        let publicAURL = try XCTUnwrap(URL(string: "https://cdn.example/queueA.m4a"))
        let secretCURL = try XCTUnwrap(URL(string: "https://private.example/queueHeaderC.m4a"))
        let streams: [String: ResolvedStream] = [
            songA.videoId: ResolvedStream(url: publicAURL, origin: .addon, mimeType: "audio/mp4"),
            songC.videoId: ResolvedStream(
                url: secretCURL, origin: .addon, mimeType: "audio/mp4",
                headers: ["Authorization": "Bearer secret-token"])
        ]

        // Eligible A -> Local B
        do {
            let transport = FakeCastReceiverTransport()
            let session = CastPrototypeSession(
                player: harness.player,
                transport: transport,
                isEnabled: true,
                resolveStream: { streams[$0.videoId] }
            )

            harness.player.play([songA, songB])
            await waitUntil("song A plays") {
                harness.player.isPlaying && harness.player.currentSong?.videoId == songA.videoId
            }

            session.connect(receiverName: "Living Room Speaker")
            XCTAssertTrue(session.isConnected)
            await waitUntil("local deck pauses during cast") { !harness.player.isPlaying }

            session.advanceToNext()
            XCTAssertEqual(harness.player.currentSong?.videoId, songB.videoId)
            XCTAssertFalse(session.isConnected)
            XCTAssertFalse(session.isRemotePlaying)
            XCTAssertNil(session.activeReceiverName)
            XCTAssertEqual(session.lastUnavailableReason, .localFile)
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertEqual(transport.loadedPayloads.map(\.payload.url), [publicAURL])
            XCTAssertTrue(harness.player.playWhenReady)
            await waitUntil("phone deck plays local B") {
                harness.player.isPlaying && harness.player.currentSong?.videoId == songB.videoId
            }
        }

        // Eligible A -> Header-gated C
        do {
            let transport = FakeCastReceiverTransport()
            let session = CastPrototypeSession(
                player: harness.player,
                transport: transport,
                isEnabled: true,
                resolveStream: { streams[$0.videoId] }
            )

            harness.player.play([songA, songC])
            await waitUntil("song A plays again") {
                harness.player.isPlaying && harness.player.currentSong?.videoId == songA.videoId
            }

            session.connect(receiverName: "Living Room Speaker")
            XCTAssertTrue(session.isConnected)

            session.advanceToNext()
            XCTAssertEqual(harness.player.currentSong?.videoId, songC.videoId)
            XCTAssertFalse(session.isConnected)
            XCTAssertEqual(session.lastUnavailableReason, .requiresHeaders)
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertEqual(transport.loadedPayloads.map(\.payload.url), [publicAURL])
            XCTAssertTrue(harness.player.playWhenReady)
            await waitUntil("phone deck plays header-gated C") {
                harness.player.isPlaying && harness.player.currentSong?.videoId == songC.videoId
            }
        }

        // Paused on receiver: Eligible A -> Local B holds B paused on phone (no speaker leak).
        do {
            let transport = FakeCastReceiverTransport()
            let session = CastPrototypeSession(
                player: harness.player,
                transport: transport,
                isEnabled: true,
                resolveStream: { streams[$0.videoId] }
            )

            harness.player.play([songA, songB])
            await waitUntil("song A plays before pause") {
                harness.player.isPlaying && harness.player.currentSong?.videoId == songA.videoId
            }

            session.connect(receiverName: "Living Room Speaker")
            await waitUntil("local deck pauses") { !harness.player.isPlaying }
            session.setPlaying(false)
            XCTAssertFalse(session.isRemotePlaying)

            session.advanceToNext()
            XCTAssertEqual(harness.player.currentSong?.videoId, songB.videoId)
            XCTAssertFalse(session.isConnected)
            XCTAssertEqual(session.lastUnavailableReason, .localFile)
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertFalse(harness.player.playWhenReady)
            XCTAssertFalse(harness.player.isPlaying)
        }
    }

    func testQueueTransitionBetweenEligibleTracksStaysConnected() async throws {
        let harness = PlayerHarness(test: self)
        let songA = try harness.song("eligA", seconds: 10)
        let songB = try harness.song("eligB", seconds: 10)
        let urlA = try XCTUnwrap(URL(string: "https://cdn.example/eligA.m4a"))
        let urlB = try XCTUnwrap(URL(string: "https://cdn.example/eligB.flac"))
        let streams: [String: ResolvedStream] = [
            songA.videoId: ResolvedStream(url: urlA, origin: .addon, mimeType: "audio/mp4"),
            songB.videoId: ResolvedStream(url: urlB, origin: .addon, mimeType: "audio/flac")
        ]

        let transport = FakeCastReceiverTransport()
        let session = CastPrototypeSession(
            player: harness.player,
            transport: transport,
            isEnabled: true,
            resolveStream: { streams[$0.videoId] }
        )

        harness.player.play([songA, songB])
        await waitUntil("song A plays") { harness.player.isPlaying }
        session.connect(receiverName: "Studio Speaker")
        XCTAssertTrue(session.isConnected)

        session.advanceToNext()
        XCTAssertTrue(session.isConnected)
        XCTAssertTrue(session.isRemotePlaying)
        XCTAssertEqual(session.remotePosition, 0, accuracy: 0.001)
        XCTAssertNil(session.lastUnavailableReason)
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertEqual(transport.disconnectCount, 0)
        XCTAssertEqual(transport.loadedPayloads.map(\.payload.url), [urlA, urlB])
        XCTAssertEqual(transport.loadedPayloads.last?.payload.mimeType, "audio/flac")
    }

    func testReceiverDisconnectResumesSingleDeckWhenPlayingAndPreservesPauseWhenPaused() async throws {
        let harness = PlayerHarness(test: self)
        let songA = try harness.song("discA", seconds: 12)
        let publicStream = ResolvedStream(
            url: try XCTUnwrap(URL(string: "https://cdn.example/discA.m4a")),
            origin: .addon,
            mimeType: "audio/mp4")

        // Playing on receiver -> disconnect resumes ONE local deck at last remote position, idempotently.
        do {
            let transport = FakeCastReceiverTransport()
            let session = CastPrototypeSession(
                player: harness.player,
                transport: transport,
                isEnabled: true,
                resolveStream: { _ in publicStream }
            )

            harness.player.play([songA])
            await waitUntil("song A plays") { harness.player.isPlaying }

            session.connect(receiverName: "Kitchen Speaker")
            XCTAssertTrue(session.isConnected)
            XCTAssertTrue(session.isRemotePlaying)
            await waitUntil("local deck pauses") { !harness.player.isPlaying }

            session.seek(to: 4.0)
            session.handleReceiverDisconnect()

            XCTAssertFalse(session.isConnected)
            XCTAssertFalse(session.isRemotePlaying)
            XCTAssertNil(session.activeReceiverName)
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertTrue(harness.player.playWhenReady)
            await waitUntil("local deck resumes playing at remote position") {
                harness.player.isPlaying && abs(harness.player.position - 4.0) < 1.2
            }

            // Duplicate disconnect is a no-op.
            session.handleReceiverDisconnect()
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertTrue(harness.player.playWhenReady)
        }

        // Paused on receiver -> disconnect keeps local deck paused (no speaker leak).
        do {
            let transport = FakeCastReceiverTransport()
            let session = CastPrototypeSession(
                player: harness.player,
                transport: transport,
                isEnabled: true,
                resolveStream: { _ in publicStream }
            )

            harness.player.play([songA])
            await waitUntil("song A plays again") { harness.player.isPlaying }

            session.connect(receiverName: "Kitchen Speaker")
            await waitUntil("local deck pauses") { !harness.player.isPlaying }
            session.setPlaying(false)
            XCTAssertEqual(transport.setPlayingCalls, [false])
            XCTAssertFalse(session.isRemotePlaying)

            session.seek(to: 3.0)
            session.handleReceiverDisconnect()

            XCTAssertFalse(session.isConnected)
            XCTAssertFalse(session.isRemotePlaying)
            XCTAssertNil(session.activeReceiverName)
            XCTAssertEqual(transport.disconnectCount, 1)
            XCTAssertFalse(harness.player.playWhenReady)
            XCTAssertFalse(harness.player.isPlaying)

            try? await Task.sleep(for: .milliseconds(250))
            XCTAssertFalse(harness.player.playWhenReady)
            XCTAssertFalse(harness.player.isPlaying)
            XCTAssertEqual(harness.player.position, 3.0, accuracy: 0.7)
        }
    }

    func testConnectingWhileAlreadyConnectedDisconnectsPriorReceiverAndPreservesRemoteState() async throws {
        let harness = PlayerHarness(test: self)
        let songA = try harness.song("switchCastA", seconds: 12)
        let publicURL = try XCTUnwrap(URL(string: "https://cdn.example/switchCastA.m4a"))
        let streamA = ResolvedStream(url: publicURL, origin: .addon, mimeType: "audio/mp4")

        let transport = FakeCastReceiverTransport()
        let session = CastPrototypeSession(
            player: harness.player,
            transport: transport,
            isEnabled: true,
            resolveStream: { _ in streamA }
        )

        harness.player.play([songA])
        await waitUntil("song A plays locally") { harness.player.isPlaying }
        harness.player.seek(to: 1.5)
        await waitUntil("song A reaches 1.2s") {
            harness.player.isPlaying && harness.player.position >= 1.2
        }

        session.connect(receiverName: "Living Room Speaker")
        await waitUntil("local deck pauses on initial connect") { !harness.player.isPlaying }
        XCTAssertTrue(session.isConnected)
        XCTAssertTrue(session.isRemotePlaying)
        XCTAssertEqual(transport.disconnectCount, 0)

        // Advance remote position while local deck stays paused at ~1.5s, then switch while playing remotely.
        session.seek(to: 4.5)
        session.connect(receiverName: "Kitchen Speaker")
        XCTAssertEqual(transport.disconnectCount, 1)
        XCTAssertTrue(session.isConnected)
        XCTAssertTrue(session.isRemotePlaying)
        XCTAssertEqual(session.remotePosition, 4.5, accuracy: 0.001)
        XCTAssertEqual(session.activeReceiverName, "Kitchen Speaker")
        XCTAssertEqual(transport.loadedPayloads.count, 2)
        XCTAssertEqual(transport.loadedPayloads.last?.autoplay, true)
        XCTAssertEqual(transport.loadedPayloads.last?.payload.startPosition ?? -1, 4.5, accuracy: 0.001)
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.player.isPlaying)

        // Pause remotely, seek, and switch again: preserved paused remote state, zero local speaker leak.
        session.setPlaying(false)
        session.seek(to: 6.0)
        session.connect(receiverName: "Bedroom Speaker")
        XCTAssertEqual(transport.disconnectCount, 2)
        XCTAssertTrue(session.isConnected)
        XCTAssertFalse(session.isRemotePlaying)
        XCTAssertEqual(session.remotePosition, 6.0, accuracy: 0.001)
        XCTAssertEqual(session.activeReceiverName, "Bedroom Speaker")
        XCTAssertEqual(transport.loadedPayloads.count, 3)
        XCTAssertEqual(transport.loadedPayloads.last?.autoplay, false)
        XCTAssertEqual(transport.loadedPayloads.last?.payload.startPosition ?? -1, 6.0, accuracy: 0.001)
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.player.isPlaying)
    }
}
