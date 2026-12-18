import AVFoundation
import AudioCache
import AudioDSP
import Automix
import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import Integrations
import ListenTogether
import Lyrics
import MediaPlayer
import NetworkLibrary
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay
import Sources
import StreamResolution
import SwiftUI
import Theming
import WebKit

// Ports BitChordApplication.kt (process-wide setup) and the service graph MainActivity.kt and
// PlaybackService.kt reached through singletons: one container, created at launch and handed to
// every view through the environment.

/// How the app was launched, for the parts of startup a test run changes.
struct AppLaunchOptions: Hashable {
    /// Restore last session's queue (paused) at launch.
    var restoresQueue = true
    /// Publish Now Playing, take remote commands and own the audio session.
    var integratesWithSystem = true
    /// A UI test run: start from an empty queue so what the test plays is what it sees.
    var isUITest = false
    /// Allow onboarding in UI tests only when `-showOnboarding` is explicitly passed.
    var showsOnboardingInUITest = false
    /// Force offline innerTube catalog and isolate persisted search history during offline UI tests.
    var isOfflineCatalog = false

    static let standard = AppLaunchOptions()

    /// Read from the process: `-uitesting` is passed by the XCUITests.
    static var current: AppLaunchOptions {
        var options = AppLaunchOptions()
        if ProcessInfo.processInfo.arguments.contains("-uitesting") {
            options.isUITest = true
            options.restoresQueue = false
            options.showsOnboardingInUITest = ProcessInfo.processInfo.arguments.contains("-showOnboarding")
            #if DEBUG
                options.isOfflineCatalog = ProcessInfo.processInfo.arguments.contains("-offlineCatalog")
            #endif
        }
        return options
    }
}

extension AppLaunchOptions {
    var catalogClient: InnerTubeClient {
        #if DEBUG
            if isOfflineCatalog {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [OfflineCatalogProtocol.self]
                return InnerTubeClient(session: URLSession(configuration: configuration), retryBaseDelay: .zero)
            }
        #endif
        return .shared
    }
}

#if DEBUG
    /// Exercise the actual offline UI without depending on DNS, Wi-Fi or a live catalogue.
    private final class OfflineCatalogProtocol: URLProtocol {
        override static func canInit(with request: URLRequest) -> Bool { true }
        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }
#endif
