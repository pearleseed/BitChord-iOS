import BitChordCore
import Foundation

/// One manifest option declared under an add-on's `quality` setting.
public struct AddonQualityOption: Codable, Hashable, Sendable, Identifiable {
    public var value: String
    public var label: String?

    public init(value: String, label: String? = nil) {
        self.value = value
        self.label = label?.nonBlank
    }

    public var id: String { value }

    /// Display label from the manifest, falling back to the raw wire value.
    public var displayLabel: String { label?.nonBlank ?? value }
}

/// Resolves a server's offered `quality` choices against the saved per-add-on selection and the
/// active global request tier.
public enum AddonQualityChoice {
    private enum TierRank: Int, Comparable {
        case low = 0
        case high = 1
        case lossless = 2

        static func < (lhs: TierRank, rhs: TierRank) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private static let explicitLosslessPhrases = normalizedPhrases([
        "lossless", "flac", "alac", "wav", "aiff", "hifi", "hi-res", "hi_res", "hires",
        "high-res", "high_res", "highres", "24-bit", "24bit", "16-bit", "16bit",
        "96 khz", "96khz", "192 khz", "192khz", "ultra", "master"
    ])
    private static let fallbackLosslessPhrases = normalizedPhrases(["max", "best"])
    private static let lowPhrases = normalizedPhrases([
        "low", "128", "128kbps", "96", "96kbps", "64", "64kbps", "min", "saver", "data"
    ])
    private static let highPhrases = normalizedPhrases([
        "high", "320", "320kbps", "256", "256kbps", "192", "192kbps",
        "normal", "standard", "medium", "mp3", "aac", "m4a", "opus", "ogg"
    ])

    /// Returns `saved` if still offered (case-insensitively preferring the server's spelling),
    /// otherwise the first offered option, or `nil` when `offered` is empty.
    public static func selection(saved: String, offered: [String]) -> String? {
        let values = offered.compactMap(\.nonBlank)
        guard !values.isEmpty else { return nil }
        if let trimmed = saved.nonBlank {
            if let exact = values.first(where: { $0 == saved }) { return exact }
            if let match = values.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return match
            }
        }
        return values.first
    }

    /// Resolves the `quality` query value for an add-on request, applying the user's saved choice
    /// first (or automatic tier matching when none was chosen) and clamping afterwards to `tierName`.
    static func effectiveQuality(saved: String?, offered: [AddonQualityOption], tierName: String) -> String? {
        guard !offered.isEmpty else { return nil }
        let ceiling = rank(forTierName: tierName)
        guard let saved = saved?.nonBlank,
            let chosen = selection(saved: saved, offered: offered.map(\.value)),
            let option = offered.first(where: { $0.value == chosen })
        else {
            return matchTier(tierName, options: offered)
        }
        let chosenRank = rank(of: option)
        switch ceiling {
        case .lossless:
            return chosen
        case .high:
            if let chosenRank, chosenRank <= .high { return chosen }
            return matchTier(AddonClient.tierHigh, options: offered)
        case .low:
            if chosenRank == .low { return chosen }
            return matchTier(AddonClient.tierLow, options: offered)
        }
    }

    static func matchTier(_ tierName: String, options: [AddonQualityOption]) -> String? {
        guard !options.isEmpty else { return nil }
        let ceiling = rank(forTierName: tierName)
        if let exact = options.first(where: {
            $0.value.caseInsensitiveCompare(tierName) == .orderedSame
                && (ceiling == .lossless || (rank(of: $0) ?? .lossless) <= ceiling)
        }) {
            return exact.value
        }
        switch ceiling {
        case .lossless:
            return options.first { rank(of: $0) == .lossless }?.value
                ?? options.first { rank(of: $0) == .high }?.value
                ?? options.first?.value
        case .high:
            return options.first { rank(of: $0) == .high }?.value
                ?? options.first { rank(of: $0) == .low }?.value
        case .low:
            return options.first { rank(of: $0) == .low }?.value
        }
    }

    private static func rank(forTierName tierName: String) -> TierRank {
        switch tierName.uppercased() {
        case AddonClient.tierLow: return .low
        case AddonClient.tierHigh: return .high
        default: return .lossless
        }
    }

    private static func rank(of option: AddonQualityOption) -> TierRank? {
        let normalized =
            " " + alphanumericTokens(in: "\(option.value) \(option.label ?? "")").joined(separator: " ") + " "
        if explicitLosslessPhrases.contains(where: normalized.contains) { return .lossless }
        let hasLow = lowPhrases.contains(where: normalized.contains)
        let hasHigh = highPhrases.contains(where: normalized.contains)
        if !hasLow, !hasHigh, fallbackLosslessPhrases.contains(where: normalized.contains) { return .lossless }
        if hasLow { return .low }
        if hasHigh { return .high }
        return nil
    }

    private static func alphanumericTokens(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func normalizedPhrases(_ phrases: [String]) -> [String] {
        phrases.map { " " + alphanumericTokens(in: $0).joined(separator: " ") + " " }
    }
}
