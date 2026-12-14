import BitChordCore
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class FirstLaunchPolicyTests: XCTestCase {
    func testUpgradeKeepsSession() {
        XCTAssertEqual(FirstLaunchPolicy.showSetup(completed: false, existingInstall: true), false)
    }

    func testCleanInstallShowsSetupWhenIncomplete() {
        XCTAssertEqual(FirstLaunchPolicy.showSetup(completed: false, existingInstall: false), true)
        XCTAssertEqual(FirstLaunchPolicy.showSetup(completed: true, existingInstall: false), false)
        XCTAssertEqual(FirstLaunchPolicy.showSetup(completed: true, existingInstall: true), false)
    }

    func testExistingInstallDetectionChecksDefaultsAccountsAndQueue() {
        let cleanDefaults = makeTestDefaults()
        XCTAssertFalse(
            FirstLaunchPolicy.isExistingInstall(
                defaults: cleanDefaults, hasStoredAccounts: false, hasPlaybackQueue: false))

        let initializedSettings = AppSettings(defaults: cleanDefaults, credentials: InMemoryCredentialStore())
        _ = initializedSettings
        XCTAssertFalse(
            FirstLaunchPolicy.isExistingInstall(
                defaults: cleanDefaults, hasStoredAccounts: false, hasPlaybackQueue: false),
            "fresh AppSettings initialization alone must not mark a clean install as existing")

        XCTAssertTrue(
            FirstLaunchPolicy.isExistingInstall(
                defaults: cleanDefaults, hasStoredAccounts: true, hasPlaybackQueue: false))
        XCTAssertTrue(
            FirstLaunchPolicy.isExistingInstall(
                defaults: cleanDefaults, hasStoredAccounts: false, hasPlaybackQueue: true))

        let upgradedDefaults = makeTestDefaults()
        upgradedDefaults.set("light", forKey: "theme_mode")
        XCTAssertTrue(
            FirstLaunchPolicy.isExistingInstall(
                defaults: upgradedDefaults, hasStoredAccounts: false, hasPlaybackQueue: false))
    }

    func testUpgradeRetainsSessionAndMarksOnboardingComplete() async {
        let defaults = makeTestDefaults()
        defaults.set(ThemeMode.light.rawValue, forKey: "theme_mode")
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let authStore = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        let profile = YouTubeProfile(
            profileId: "p1", name: "Maya", handle: "@maya", isBrandAccount: false)
        let session = GoogleAccountSession(
            accountId: "acc1", cookie: "SAPISID=secret; SID=sid", name: "Maya", email: "maya@example.com",
            profiles: [profile], activeProfileId: "p1")
        authStore.upsertSession(session)

        let model = makeOnboardingApp(self, settings: settings, authStore: authStore)
        XCTAssertFalse(model.firstLaunch.isPresented)
        XCTAssertTrue(model.settings.onboardingCompleted)
        XCTAssertEqual(model.settings.themeMode, .light)

        await model.restoreListener()
        XCTAssertTrue(model.accounts.isSignedIn)
        XCTAssertEqual(model.accounts.activeAccountId, "acc1")
        XCTAssertEqual(model.accounts.activeProfileId, "p1")
    }

    func testCleanInstallShowsOnboardingAndSkippingGoesStraightToMusic() {
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings)

        XCTAssertTrue(model.firstLaunch.isPresented)
        XCTAssertFalse(model.settings.onboardingCompleted)

        model.firstLaunch.skip()

        XCTAssertFalse(model.firstLaunch.isPresented)
        XCTAssertTrue(model.settings.onboardingCompleted)
        XCTAssertFalse(model.accounts.isSignedIn)

        let relaunched = FirstLaunchCoordinator(settings: settings, defaults: defaults)
        XCTAssertFalse(relaunched.isPresented)
    }

    func testCompletingOnboardingSavesOptionalDisplayName() {
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings)

        XCTAssertTrue(model.firstLaunch.isPresented)
        model.firstLaunch.displayName = "  Alex  "
        model.firstLaunch.complete()

        XCTAssertFalse(model.firstLaunch.isPresented)
        XCTAssertTrue(model.settings.onboardingCompleted)
        XCTAssertEqual(model.settings.onboardingDisplayName, "Alex")
    }

    func testPendingLinkIsPreservedDuringOnboardingAndDeliveredOnSkip() throws {
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings)

        XCTAssertTrue(model.firstLaunch.isPresented)
        let url = try XCTUnwrap(URL(string: "https://music.youtube.com/search?q=daft+punk"))
        model.open(url)

        XCTAssertEqual(model.firstLaunch.pendingLink, .search(query: "daft punk", play: false))
        XCTAssertNil(model.router.pendingSearch, "deep link must wait until onboarding closes")

        model.firstLaunch.skip()

        XCTAssertFalse(model.firstLaunch.isPresented)
        XCTAssertNil(model.firstLaunch.pendingLink)
        XCTAssertEqual(model.router.selectedTab, .search)
        XCTAssertEqual(model.router.pendingSearch, AppRouter.PendingSearch(query: "daft punk", play: false))
    }

    func testProfileSwitchWorksAfterSkippingOnboarding() async {
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let authStore = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings, authStore: authStore)

        XCTAssertTrue(model.firstLaunch.isPresented)
        model.firstLaunch.skip()
        XCTAssertFalse(model.firstLaunch.isPresented)

        let personal = YouTubeProfile(
            profileId: "personal", name: "Personal", handle: "@personal", isBrandAccount: false)
        let brand = YouTubeProfile(
            profileId: "brand", name: "Brand", handle: "@brand", isBrandAccount: true)
        authStore.upsertSession(
            GoogleAccountSession(
                accountId: "acc1", cookie: "SAPISID=secret; SID=sid", name: "User", email: "a@example.com",
                profiles: [personal, brand], activeProfileId: "personal"))

        await model.restoreListener()
        await model.accounts.selectProfile(accountId: "acc1", profileId: "brand")

        XCTAssertEqual(model.accounts.activeProfileId, "brand")
        XCTAssertFalse(model.firstLaunch.isPresented)
    }

    func testUITestSuppressesOnboardingUnlessExplicitlyRequested() {
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let suppressed = makeOnboardingApp(
            self, settings: settings,
            launch: AppLaunchOptions(
                restoresQueue: false, integratesWithSystem: false, isUITest: true, showsOnboardingInUITest: false))
        XCTAssertFalse(suppressed.firstLaunch.isPresented)

        let forced = makeOnboardingApp(
            self, settings: settings,
            launch: AppLaunchOptions(
                restoresQueue: false, integratesWithSystem: false, isUITest: true, showsOnboardingInUITest: true))
        XCTAssertTrue(forced.firstLaunch.isPresented)
    }

    func testRecentSearchEditPopulatesQueryAndReturnsToSuggestionsWithoutSubmitting() async throws {
        let defaults = makeTestDefaults()
        let history = SearchHistory(defaults: defaults)
        let catalog = ScriptedCatalog()
        catalog.suggestionsAnswer = { input in ["\(input) mix"] }
        catalog.searchAnswer = { query, _ in .init(rows: [track(query)], continuation: nil) }

        let search = SearchModel(
            catalog: catalog, history: history, suggestDelay: .milliseconds(5), typeaheadDelay: .milliseconds(10))

        search.onQueryChange("daft")
        search.submit()
        await waitUntil("submitted search lands") { search.results?.value != nil }

        XCTAssertEqual(history.recent.first?.entityType, .query)
        XCTAssertEqual(history.recent.first?.title, "daft")
        let initialStamp = try XCTUnwrap(history.recent.first?.timestamp)
        let callsBeforeEdit = catalog.calls.filter { $0.hasPrefix("search:") }.count

        search.onQueryChange("")
        XCTAssertNil(search.results)

        search.editQuery("daft")
        XCTAssertEqual(search.query, "daft")
        XCTAssertTrue(search.isSuggesting)
        XCTAssertNil(search.results)
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }.count, callsBeforeEdit)
        XCTAssertEqual(history.recent.count, 1)
        XCTAssertEqual(history.recent.first?.timestamp, initialStamp)

        await waitUntil("suggestions arrive for edited query") { search.visibleSuggestions == ["daft mix"] }
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }.count, callsBeforeEdit)

        search.onQueryChange("daft punk")
        search.submit()
        await waitUntil("edited query search lands") { search.results?.value?.first?.song?.videoId == "daft punk" }
        XCTAssertEqual(history.recent.map(\.title), ["daft punk", "daft"])
    }

    func testOnboardingViewRendersControlsAndSkipButtonCompletesSetup() async throws {
        await enableAccessibilityTree()
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings)
        let hosted = await host(OnboardingView(coordinator: model.firstLaunch), app: model, timeout: 0.5)

        let skipButton = await hosted.view.control(identifier: "onboarding.skip", label: L10n.onboardingSkip)
        let signInButton = await hosted.view.control(identifier: "onboarding.signIn", label: L10n.signInYoutubeMusic)
        let continueButton = await hosted.view.control(
            identifier: "onboarding.continue", label: L10n.onboardingContinue)
        XCTAssertNotNil(skipButton)
        XCTAssertNotNil(signInButton)
        XCTAssertNotNil(continueButton)

        XCTAssertTrue(try XCTUnwrap(skipButton).accessibilityActivate())
        await waitUntil("skip closes onboarding") {
            !model.firstLaunch.isPresented && model.settings.onboardingCompleted
        }
    }

    func testOnboardingSignInSheetReceivesSettingsAndAppShellHandlesUniversalLink() async throws {
        await enableAccessibilityTree()
        let defaults = makeTestDefaults()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let model = makeOnboardingApp(self, settings: settings)
        settings.appFont = .serif

        let hosted = await host(OnboardingView(coordinator: model.firstLaunch), app: model, timeout: 0.5)
        let foundSignInButton = await hosted.view.control(
            identifier: "onboarding.signIn", label: L10n.signInYoutubeMusic)
        let signInButton = try XCTUnwrap(foundSignInButton)
        XCTAssertTrue(signInButton.accessibilityActivate())
        try? await Task.sleep(for: .milliseconds(300))

        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = try XCTUnwrap(URL(string: "https://music.youtube.com/search?q=justice"))
        if let url = activity.webpageURL {
            model.open(url)
        }
        XCTAssertEqual(model.firstLaunch.pendingLink, .search(query: "justice", play: false))
    }

    private func makeTestDefaults() -> UserDefaults {
        let suite = "bitchord.firstlaunch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeOnboardingApp(
        _ test: XCTestCase,
        settings: AppSettings,
        authStore: YouTubeAuthStore = YouTubeAuthStore(credentials: InMemoryCredentialStore()),
        launch: AppLaunchOptions = AppLaunchOptions(restoresQueue: false, integratesWithSystem: false, isUITest: false)
    ) -> AppModel {
        let model = AppModel(
            settings: settings,
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: makeTestDefaults()),
            network: NetworkMonitor(),
            innerTube: InnerTubeClient(
                session: InnerTubeStub.session(), language: { "en" }, retryBaseDelay: .milliseconds(1)),
            audioCache: nil,
            launch: launch,
            authStore: authStore
        )
        let engine = model.engine
        test.addTeardownBlock { @MainActor in engine.shutdown() }
        return model
    }
}
