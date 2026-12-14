import BitChordCore
import SwiftUI

/// Skippable first-launch setup offering an optional display name and optional YouTube Music
/// sign-in before landing straight on music.
struct OnboardingView: View {
    @Bindable var coordinator: FirstLaunchCoordinator
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var showingSignIn = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: AppSymbol.musicNote)
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)

                        Text(L10n.onboardingWelcomeTitle)
                            .font(AppTheme.Typeface.display)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)

                        Text(L10n.onboardingWelcomeSubtitle)
                            .font(AppTheme.Typeface.body)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 16)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.onboardingNameLabel)
                            .font(AppTheme.Typeface.title)
                            .foregroundStyle(.primary)

                        TextField(L10n.onboardingNamePlaceholder, text: $coordinator.displayName)
                            .textContentType(.name)
                            .submitLabel(.done)
                            .focused($nameFocused)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                Color(.secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .accessibilityIdentifier("onboarding.nameField")
                            .onSubmit { nameFocused = false }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            nameFocused = false
                            showingSignIn = true
                        } label: {
                            Label(L10n.signInYoutubeMusic, systemImage: AppSymbol.account)
                                .font(AppTheme.Typeface.title)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("onboarding.signIn")

                        Text(L10n.onboardingSignInHint)
                            .font(AppTheme.Typeface.bodySmall)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        nameFocused = false
                        coordinator.complete()
                    } label: {
                        Text(L10n.onboardingContinue)
                            .font(AppTheme.Typeface.title)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("onboarding.continue")
                }
                .padding(.horizontal, BrowseMetrics.gutter)
                .padding(.bottom, 32)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.onboardingSkip) {
                        nameFocused = false
                        coordinator.skip()
                    }
                    .accessibilityIdentifier("onboarding.skip")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.onboarding")
        .sheet(isPresented: $showingSignIn) {
            GoogleSignInScreen(onSignedIn: {
                showingSignIn = false
                coordinator.complete()
            })
            .environment(model)
            .environment(router)
            .environment(settings)
            .preferredColorScheme(settings.themeMode.colorScheme)
            .fontDesign(settings.appFont.fontDesign)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
        }
    }
}
