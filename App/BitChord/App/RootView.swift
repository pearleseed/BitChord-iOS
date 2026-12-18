import BitChordCore
import SwiftUI

/// The window's root: builds the app once and hands it to every view through the environment.
///
/// In the unit-test host no app is built (tests construct what they exercise), so a test run
/// never starts the engine, restores a queue or talks to the network.
struct RootView: View {
    // `AppModel.current` first: a widget button, Siri or CarPlay may have started the app in the
    // background before any window existed (SystemAppAccess), and there must be one app, not two.
    @State private var model: AppModel? = RootView.isUnitTestHost ? nil : (AppModel.current ?? AppModel.live())

    /// XCTest injects its configuration into the host app's environment; UI tests don't (their
    /// runner is a separate process), so they get the real app.
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some View {
        if let model {
            AppShell(model: model)
        } else {
            Color(.systemBackground)
        }
    }
}

/// The running app: the tab shell with every environment value it reads, the theme and language,
/// deep links, and the scene lifecycle.
struct AppShell: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var firstLaunch = model.firstLaunch
        RootTabView()
            .modifier(AppEnvironmentModifier(model: model))
            .onOpenURL { url in model.open(url) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { model.open(url) }
            }
            .onChange(of: scenePhase) { _, phase in
                model.scenePhaseChanged(phase)
            }
            .task { model.start() }
            .fullScreenCover(isPresented: $firstLaunch.isPresented) {
                OnboardingView(coordinator: model.firstLaunch)
                    .modifier(AppEnvironmentModifier(model: model))
                    .onOpenURL { url in model.open(url) }
                    .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                        if let url = activity.webpageURL { model.open(url) }
                    }
            }
    }
}

/// Injects the shared app environment values once for the root shell, onboarding cover, and
/// Catalyst-presented sheets/covers.
struct AppEnvironmentModifier: ViewModifier {
    let model: AppModel
    let router: AppRouter
    let player: PlayerController
    let settings: AppSettings
    let likeState: LikeState
    let searchHistory: SearchHistory
    let locale: Locale
    let layoutDirection: LayoutDirection
    let languageRevision: Int
    var themed = true

    init(model: AppModel, themed: Bool = true) {
        self.model = model
        self.router = model.router
        self.player = model.player
        self.settings = model.settings
        self.likeState = model.likeState
        self.searchHistory = model.searchHistory
        self.locale = LanguageBundle.locale
        self.layoutDirection = LanguageBundle.layoutDirection
        self.languageRevision = model.languageRevision
        self.themed = themed
    }

    init(
        model: AppModel,
        router: AppRouter,
        player: PlayerController,
        settings: AppSettings,
        likeState: LikeState,
        searchHistory: SearchHistory,
        locale: Locale,
        layoutDirection: LayoutDirection,
        languageRevision: Int = 0,
        themed: Bool = true
    ) {
        self.model = model
        self.router = router
        self.player = player
        self.settings = settings
        self.likeState = likeState
        self.searchHistory = searchHistory
        self.locale = locale
        self.layoutDirection = layoutDirection
        self.languageRevision = languageRevision
        self.themed = themed
    }

    func body(content: Content) -> some View {
        content
            .environment(model)
            .environment(router)
            .environment(player)
            .environment(settings)
            .environment(\.reduceAppAnimation, settings.reduceAnimation)
            .environment(likeState)
            .environment(searchHistory)
            // Theme.kt: System follows the device; Light and Dark force it on every screen,
            // presented sheets included.
            .preferredColorScheme(themed ? settings.themeMode.colorScheme : nil)
            .fontDesign(settings.appFont.fontDesign)
            // The in-app language (LanguageBundle): number formats and right-to-left mirroring.
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
    }
}

private struct ReduceAppAnimationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var reduceAppAnimation: Bool {
        get { self[ReduceAppAnimationKey.self] }
        set { self[ReduceAppAnimationKey.self] = newValue }
    }

    var prefersReducedMotion: Bool { accessibilityReduceMotion || reduceAppAnimation }
}
