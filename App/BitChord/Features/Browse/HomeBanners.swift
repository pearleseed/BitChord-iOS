import BitChordCore
import SwiftUI

/// Common.kt's `SignInBanner`: a rounded panel inviting the guest to sign in.
struct SignInBanner: View {
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        // Side by side as on Android; at the accessibility text sizes the button drops under the
        // text, or the pair runs off the screen's edge.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: colorSchemeContrast)
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(.signInYoutubeMusic))
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                Text(tr(.personalizedRecommendations))
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(tr(.signIn), action: onSignIn)
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.prominentAction)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
        .contentShape(shape)
        .onTapGesture(perform: onSignIn)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSignIn() }
        .accessibilityIdentifier("home.signInBanner")
    }
}

/// Common.kt's `MessageState`: a centred line of text and, optionally, one action under it.
struct BrowseMessage: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .tint(.primary)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrowseMetrics.gutter + 12)
        .padding(.vertical, 48)
        .accessibilityIdentifier("browse.message")
    }
}
