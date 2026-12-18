import Testing

@testable import PlaybackPolicy

/// Whether a stream URL is audio or an index of it (ports StreamContainerTest, plus the declared and
/// served halves it doesn't cover).
@Suite("Stream Container")
struct StreamContainerTests {
    @Test(
        "markedForManifestReopen appends manifest_reopen query parameter for manifest mimes",
        arguments: [
            (
                "bitchord://watch?v=iQnRCdtECl8&n=Wait&a=M83&d=344",
                "application/dash+xml",
                "bitchord://watch?v=iQnRCdtECl8&n=Wait&a=M83&d=344&manifest_reopen=dash"
            ),
            (
                "bitchord://source?s=addon-1&t=track-2&n=Wait#part",
                "application/x-mpegURL",
                "bitchord://source?s=addon-1&t=track-2&n=Wait&manifest_reopen=hls#part"
            ),
            (
                "bitchord://watch?v=iQnRCdtECl8",
                "audio/flac",
                "bitchord://watch?v=iQnRCdtECl8"
            ),
            (
                "bitchord://source",
                StreamContainer.hlsMimeType,
                "bitchord://source?manifest_reopen=hls"
            )
        ]
    )
    func manifestReopenMarking(original: String, mime: String, expected: String) {
        #expect(StreamContainer.markedForManifestReopen(original, mime: mime) == expected)
    }

    @Test(
        "Extension decides manifest MIME when nothing was declared",
        arguments: [
            ("https://cdn.example/t/master.m3u8?token=a.b", StreamContainer.hlsMimeType as String?, true),
            ("https://cdn.example/t/manifest.MPD", StreamContainer.dashMimeType as String?, true),
            ("https://cdn.example/t/track.flac?format=m3u8", nil, false),
            ("https://cdn.example/dash/123", nil, false),
            ("https://cdn.example/t/track.m4a", nil, false),
            ("https://cdn.example/t/index.m3u8", StreamContainer.hlsMimeType as String?, true)
        ]
    )
    func extensionDecidesManifestMime(url: String, expectedMime: String?, expectedIsManifest: Bool) {
        let container = StreamContainer()
        #expect(container.manifestMime(of: url) == expectedMime)
        #expect(container.isManifest(url) == expectedIsManifest)
    }

    @Test("Declared transport outranks extension and ignores unknown transports")
    func declaredTransportBehavior() {
        let container = StreamContainer()
        let url = "https://addon.example/dash/3919244?sig=abc"
        #expect(container.transport(of: url) == nil)

        container.declare(url, transport: "HLS")
        #expect(container.transport(of: url) == .hls)
        #expect(container.manifestMime(of: url) == StreamContainer.hlsMimeType)
        #expect(StreamContainer.Transport.hls.playsInAVFoundation)
        #expect(!StreamContainer.Transport.dash.playsInAVFoundation)

        container.declare("https://addon.example/x", transport: "smooth")
        #expect(container.manifestMime(of: "https://addon.example/x") == nil)
    }

    @Test("Last served URL determines manifestServing status")
    func lastServedURLWins() {
        let container = StreamContainer()
        container.served("track", from: "https://cdn.example/a/index.mpd")
        #expect(container.manifestServing("track") == StreamContainer.dashMimeType)

        container.served("track", from: "https://rr1.googlevideo.com/videoplayback?itag=140")
        #expect(container.manifestServing("track") == nil)
        #expect(container.manifestServing("never-served") == nil)
    }

    @Test("Declarations are bounded to maxRemembered")
    func declarationsAreBounded() {
        let container = StreamContainer()
        for index in 0..<StreamContainer.maxRemembered {
            container.declare("https://addon.example/\(index)", transport: "dash")
        }
        #expect(container.transport(of: "https://addon.example/0") == .dash)
        container.declare("https://addon.example/overflow", transport: "dash")
        #expect(container.transport(of: "https://addon.example/0") == nil)
        #expect(container.transport(of: "https://addon.example/overflow") == .dash)
    }
}
