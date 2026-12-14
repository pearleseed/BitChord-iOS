import BitChordCore
import Foundation

/// Separates clean installs from upgrades on first launch so existing accounts, queues, and
/// settings survive untouched, and holds deep links until onboarding finishes or is skipped.
enum FirstLaunchPolicy {
    private static let nonSetupIndicatorKeys: Set<String> = [
        "onboarding_completed",
        "onboarding_display_name",
        "audio_quality_download"
    ]

    static func showSetup(completed: Bool, existingInstall: Bool) -> Bool {
        !completed && !existingInstall
    }

    static func isExistingInstall(
        defaults: UserDefaults = .standard,
        hasStoredAccounts: Bool,
        hasPlaybackQueue: Bool
    ) -> Bool {
        if hasStoredAccounts || hasPlaybackQueue {
            return true
        }
        return AppSettings.allStorageKeys.contains { key in
            !nonSetupIndicatorKeys.contains(key) && defaults.object(forKey: key) != nil
        }
    }

    static func hasSavedPlaybackQueue(in directory: URL?) -> Bool {
        guard let directory else { return false }
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        else {
            return false
        }
        for case let url as URL in enumerator where url.lastPathComponent == "last_played_queue.json" {
            return true
        }
        return false
    }
}

/// Coordinates first-launch onboarding presentation, optional display name persistence, and
/// deferred deep-link delivery.
@MainActor
@Observable
final class FirstLaunchCoordinator {
    var isPresented = false
    var displayName: String
    private(set) var pendingLink: DeepLink?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onDeliverLink: ((DeepLink) -> Void)?

    init(
        settings: AppSettings,
        defaults: UserDefaults = .standard,
        existingInstall: Bool? = nil,
        hasStoredAccounts: Bool = false,
        hasPlaybackQueue: Bool = false,
        suppressOnboarding: Bool = false,
        forceSetup: Bool = false,
        onDeliverLink: ((DeepLink) -> Void)? = nil
    ) {
        self.settings = settings
        self.defaults = defaults
        self.displayName = settings.onboardingDisplayName
        self.onDeliverLink = onDeliverLink
        evaluateLaunch(
            existingInstall: existingInstall,
            hasStoredAccounts: hasStoredAccounts,
            hasPlaybackQueue: hasPlaybackQueue,
            suppressOnboarding: suppressOnboarding,
            forceSetup: forceSetup
        )
    }

    private func evaluateLaunch(
        existingInstall: Bool?,
        hasStoredAccounts: Bool,
        hasPlaybackQueue: Bool,
        suppressOnboarding: Bool,
        forceSetup: Bool
    ) {
        if forceSetup {
            isPresented = true
            return
        }
        if suppressOnboarding {
            isPresented = false
            return
        }
        if defaults.object(forKey: "onboarding_completed") != nil {
            isPresented = FirstLaunchPolicy.showSetup(
                completed: settings.onboardingCompleted,
                existingInstall: false
            )
            return
        }
        let detectedExisting =
            existingInstall
            ?? FirstLaunchPolicy.isExistingInstall(
                defaults: defaults,
                hasStoredAccounts: hasStoredAccounts,
                hasPlaybackQueue: hasPlaybackQueue
            )
        let shouldShow = FirstLaunchPolicy.showSetup(
            completed: settings.onboardingCompleted,
            existingInstall: detectedExisting
        )
        if shouldShow {
            settings.onboardingCompleted = false
            isPresented = true
        } else {
            settings.onboardingCompleted = true
            isPresented = false
        }
    }

    /// Defers `link` while onboarding is presented. Returns `true` when held for later delivery.
    @discardableResult
    func deferIfNeeded(_ link: DeepLink) -> Bool {
        guard isPresented else { return false }
        pendingLink = link
        return true
    }

    /// Skips onboarding straight to music and replays any link opened while onboarding was up.
    func skip() {
        settings.onboardingCompleted = true
        isPresented = false
        deliverPendingLink()
    }

    /// Saves the optional display name, completes onboarding, and replays any pending link.
    func complete() {
        settings.onboardingDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.onboardingCompleted = true
        isPresented = false
        deliverPendingLink()
    }

    private func deliverPendingLink() {
        guard let link = pendingLink else { return }
        pendingLink = nil
        onDeliverLink?(link)
    }
}
