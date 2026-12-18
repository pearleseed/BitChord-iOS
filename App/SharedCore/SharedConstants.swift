import Foundation

/// Code compiled into the app, the widget extension and the Share Extension.
enum SharedConstants {
    /// App Group shared by the app and its extensions (the now-playing snapshot, the share inbox).
    static let nativeAppGroup = "group.com.music.bitchord"
    static let appGroup: String = {
        let bundle = Bundle.main
        let groups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        // Some signers advertise remapped groups only in the host bundle.
        let hostGroups: [String]
        if bundle.bundleURL.pathExtension == "appex" {
            let appURL = bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            hostGroups = Bundle(url: appURL)?.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        } else {
            hostGroups = []
        }
        return selectAppGroup(native: nativeAppGroup, advertised: groups + hostGroups) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }()

    static func selectAppGroup(native: String, advertised: [String], canAccess: (String) -> Bool) -> String {
        advertised.first { $0.hasPrefix(native + ".") && canAccess($0) } ?? native
    }

    /// The app's own URL scheme (`CFBundleURLSchemes` in BitChord-Info.plist).
    static let urlScheme = "bitchord"

    /// Opens the full player: the widget's tap target (Android's `PlayerDeepLink.EXTRA_OPEN_PLAYER`).
    static let openPlayerURL = URL(string: "bitchord://player")!

    /// Opens the Listen Together screen: the Live Activity's tap target.
    static let openListenTogetherURL = URL(string: "bitchord://listen-together")!

    /// The class the app registers under this Objective-C name to serve the widget's buttons and
    /// Siri. Looked up at run time because the widget and Share Extension are compiled from the same
    /// Shared sources but don't contain it (see ``SystemIntentBridge``).
    static let intentHandlerClassName = "BitChordSystemIntentHandler"
}
