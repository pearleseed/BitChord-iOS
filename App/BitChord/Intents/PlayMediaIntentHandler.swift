import Intents
import UIKit

/// "Hey Siri, play Daft Punk in BitChord": SiriKit's media intent, handled inside the app.
///
/// Siri resolves the words into `mediaSearch`; the app searches and plays the best match, or
/// resumes when nothing was named ("Hey Siri, play music in BitChord"). While driving this is
/// CarPlay's search too — CarPlay gives audio apps no on-screen search.
final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let query = Self.query(of: intent)
        let outcome = await Self.play(query)
        return INPlayMediaIntentResponse(code: Self.code(for: outcome), userActivity: nil)
    }

    @MainActor
    private static func play(_ query: String?) async -> SystemPlayOutcome {
        await SystemIntentBridge.handler?.play(request: query) ?? .unavailable
    }

    private static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// The words to search for: the media's name, else its artist or album ("play some Daft Punk").
    static func query(of intent: INPlayMediaIntent) -> String? {
        let search = intent.mediaSearch
        let mediaName = normalized(search?.mediaName)
        let artistName = normalized(search?.artistName)
        let albumName = normalized(search?.albumName)
        guard var query = [mediaName, artistName, albumName].compactMap({ $0 }).first else { return nil }
        // "Play Get Lucky by Daft Punk": the artist narrows the search the way typing both would.
        if mediaName != nil, let artist = artistName, !query.localizedCaseInsensitiveContains(artist) {
            query += " \(artist)"
        }
        return query
    }

    static func code(for outcome: SystemPlayOutcome) -> INPlayMediaIntentResponseCode {
        switch outcome {
        case .playing, .resumed: return .success
        // The search results need the screen.
        case .showedSearch: return .continueInApp
        case .nothingToPlay: return .failureNoUnplayedContent
        case .searchFailed, .unavailable: return .failure
        }
    }
}

extension AppDelegate {
    /// In-app Siri intent handling (no Intents extension): Siri's media requests land here.
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? PlayMediaIntentHandler() : nil
    }
}
