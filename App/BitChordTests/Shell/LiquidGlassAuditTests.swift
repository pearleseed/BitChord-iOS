import BitChordCore
import ListenTogether
import PlaybackPolicy
import Replay
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class LiquidGlassAuditTests: XCTestCase {
    func testAdaptiveSurfacesRenderAcrossStylesContrastAndReduceTransparency() {
        let regularSettings = makeSettingsTestSettings()
        let opaqueSettings = makeSettingsTestSettings()
        opaqueSettings.reduceDynamicBlur = true

        for (label, settings, scheme, contrast) in [
            ("light regular", regularSettings, ColorScheme.light, ColorSchemeContrast.standard),
            ("dark increased contrast", regularSettings, ColorScheme.dark, ColorSchemeContrast.increased),
            ("reduce dynamic blur", opaqueSettings, ColorScheme.dark, ColorSchemeContrast.standard)
        ] {
            let root = AdaptiveSurfaceAuditHarness()
                .environment(settings)
                .environment(\.colorScheme, scheme)
            let host = UIHostingController(rootView: root)
            if contrast == .increased {
                host.traitOverrides.accessibilityContrast = .high
            }
            let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 393, height: 852)))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            assertRendered(host, label)
        }
    }

    func testUpgradedGlassControlsRenderCleanlyInLightAndDarkMode() {
        let app = makeAccountTestApp()

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let suite = VStack(spacing: 12) {
                QueueNoticeView(notice: QueueNotice(message: "Added to queue", symbol: "text.badge.plus"))
                SearchFilterPills(filter: .songs) { _ in }
                ReplayPeriodPicker(selected: .thisYear, ink: scheme == .dark ? .white : .black, dark: scheme == .dark) {
                    _ in
                }
            }
            .padding()
            .environment(app)
            .environment(app.settings)
            .environment(\.colorScheme, scheme)

            assertRendered(hostAndLayOut(suite), "glass components \(scheme)")
            settingsHostAndLayOut(
                NavigationStack { EqualizerScreen() }
                    .settingsTestEnvironment(app)
                    .environment(\.colorScheme, scheme)
            )
        }
    }

    func testUpgradedGlassSheetsRenderCleanlyInLightAndDarkMode() {
        let app = makeAccountTestApp()
        let pipeline = AudioPipeline.build(stats: nil, output: AudioOutputStatus.Snapshot(), dsp: .init())

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            assertRendered(
                hostAndLayOut(
                    AudioOutputSheet(accountName: "Listener") { pipeline }
                        .environment(app.settings)
                        .environment(\.colorScheme, scheme)
                ),
                "output sheet \(scheme)"
            )
            assertRendered(
                hostAndLayOut(
                    AudioPipelineSheet(pipeline: pipeline, isPlaying: true)
                        .environment(app.settings)
                        .environment(\.colorScheme, scheme)
                ),
                "pipeline sheet \(scheme)"
            )
            assertRendered(
                hostAndLayOut(
                    SettingsChoiceSheet(
                        symbol: "wifi",
                        title: tr(.audioQuality),
                        subtitle: tr(.audioQualityConnection(tr(.wifi))),
                        options: AudioQuality.allCases.map {
                            SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.detail)
                        },
                        selected: .lossless,
                        onSelect: { _ in }
                    )
                    .environment(app.settings)
                    .environment(\.colorScheme, scheme)
                ),
                "choice sheet \(scheme)"
            )
        }
    }

    func testPartyLiveActivityAttributesRoundTripAndStateMapping() throws {
        let attributes = PartyLiveActivityAttributes(roomCode: "K7Q2XD", hostName: "Alex")
        let initialState = PartyLiveActivityAttributes.ContentState(
            trackTitle: "Midnight City",
            artistName: "M83",
            memberCount: 4,
            isPlaying: true,
            isHost: true
        )
        let encoded = try JSONEncoder().encode(initialState)
        let decoded = try JSONDecoder().decode(PartyLiveActivityAttributes.ContentState.self, from: encoded)
        XCTAssertEqual(decoded, initialState)
        XCTAssertEqual(attributes.roomCode, "K7Q2XD")
        XCTAssertEqual(attributes.hostName, "Alex")

        // Solo state produces nil attributes and empty content state.
        let solo = PartySessionState()
        XCTAssertNil(PartyLiveActivityManager.attributes(from: solo))
        let soloContent = PartyLiveActivityManager.contentState(from: solo)
        XCTAssertFalse(soloContent.isPlaying)
        XCTAssertEqual(soloContent.memberCount, 0)
        XCTAssertEqual(soloContent.trackTitle, "")

        // Active host state
        let hostMember = PartyMember(memberId: "m1", displayName: "Host User", isHost: true, connected: true)
        let guestMember = PartyMember(memberId: "m2", displayName: "Guest User", isHost: false, connected: true)
        let track = PartyTrack(videoId: "v1", title: "Track One", artist: "Artist One")
        let hostParty = PartySessionState(
            code: "ROOM42",
            you: hostMember,
            members: [hostMember, guestMember],
            playback: PartyPlayback(track: track, isPlaying: true)
        )
        let hostAttrs = try XCTUnwrap(PartyLiveActivityManager.attributes(from: hostParty))
        XCTAssertEqual(hostAttrs.roomCode, "ROOM42")
        XCTAssertEqual(hostAttrs.hostName, "Host User")
        let hostState = PartyLiveActivityManager.contentState(from: hostParty)
        XCTAssertEqual(hostState.trackTitle, "Track One")
        XCTAssertEqual(hostState.artistName, "Artist One")
        XCTAssertEqual(hostState.memberCount, 2)
        XCTAssertTrue(hostState.isPlaying)
        XCTAssertTrue(hostState.isHost)

        // Active listener state
        let listenerParty = PartySessionState(
            code: "ROOM42",
            you: guestMember,
            members: [hostMember, guestMember],
            playback: PartyPlayback(track: track, isPlaying: false)
        )
        let listenerState = PartyLiveActivityManager.contentState(from: listenerParty)
        XCTAssertFalse(listenerState.isPlaying)
        XCTAssertFalse(listenerState.isHost)
        XCTAssertEqual(listenerState.memberCount, 2)
    }
}

private struct AdaptiveSurfaceAuditHarness: View {
    @Namespace private var glassNamespace
    @Namespace private var zoomNamespace

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Regular Glass")
                    .padding()
                    .modifier(ControlSurface(shape: Capsule(), legacy: .regularMaterial, interactive: true))
                    .adaptiveGlassID("regular", in: glassNamespace)
                    .adaptiveGlassTransition(.matchedGeometry)

                Text("Clear Tinted Glass")
                    .padding()
                    .modifier(
                        ControlSurface(
                            shape: Capsule(),
                            legacy: .ultraThinMaterial,
                            interactive: false,
                            glassStyle: .clear,
                            tint: .accentColor
                        )
                    )
                    .adaptiveGlassID("clear", in: glassNamespace)
                    .adaptiveGlassTransition(.materialize)

                Button("Glass Action") {}
                    .adaptiveGlassButton(prominent: false, clear: true, tint: .red)
                    .adaptiveGlassTransition(.identity)

                Button("Prominent Action") {}
                    .adaptiveGlassButton(prominent: true, tint: .blue)

                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.2))
                    .frame(height: 60)
                    .adaptiveBackgroundExtension()
                    .adaptiveMatchedTransitionSource(id: "card", in: zoomNamespace)
                    .adaptiveNavigationZoom(sourceID: "card", in: zoomNamespace)
            }
            .padding()
            .modifier(GlassControlGroup(spacing: 10))
        }
        .adaptiveScrollEdgeEffect(.top)
    }
}
