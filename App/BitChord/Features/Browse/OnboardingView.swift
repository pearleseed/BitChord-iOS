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
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.reduceAppAnimation) private var reduceAppAnimation
    @State private var showingSignIn = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: AppSymbol.musicNote)
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)

                        Text(tr(.onboardingWelcomeTitle))
                            .font(AppTheme.Typeface.display)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)

                        Text(tr(.onboardingWelcomeSubtitle))
                            .font(AppTheme.Typeface.body)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 16)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr(.onboardingNameLabel))
                            .font(AppTheme.Typeface.title)
                            .foregroundStyle(.primary)

                        let fieldShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                        TextField(tr(.onboardingNamePlaceholder), text: $coordinator.displayName)
                            .textContentType(.name)
                            .submitLabel(.done)
                            .focused($nameFocused)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemFill), in: fieldShape)
                            .overlay {
                                if colorSchemeContrast == .increased {
                                    let stroke = AppTheme.borderStroke(.clear, contrast: colorSchemeContrast)
                                    fieldShape.strokeBorder(stroke.color, lineWidth: stroke.width)
                                }
                            }
                            .accessibilityIdentifier("onboarding.nameField")
                            .onSubmit { nameFocused = false }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            nameFocused = false
                            showingSignIn = true
                        } label: {
                            Label(tr(.signInYoutubeMusic), systemImage: AppSymbol.account)
                                .font(AppTheme.Typeface.title)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("onboarding.signIn")

                        Text(tr(.onboardingSignInHint))
                            .font(AppTheme.Typeface.bodySmall)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        nameFocused = false
                        coordinator.complete()
                    } label: {
                        Text(tr(.onboardingContinue))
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
                    Button(tr(.onboardingSkip)) {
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
            .environment(\.reduceAppAnimation, reduceAppAnimation)
            .preferredColorScheme(settings.themeMode.colorScheme)
            .fontDesign(settings.appFont.fontDesign)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            .presentationDetents([.large])
        }
    }
}
