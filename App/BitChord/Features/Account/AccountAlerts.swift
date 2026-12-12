import BitChordCore
import Integrations
import SwiftUI

// Ports the frosted alert shell of ui/components/AccountAlerts.kt (AlertScaffold, AlertRule,
// AlertAction, PillTextField, ChoiceRow) for the alerts the account screens open: the ListenBrainz
// token, the Last.fm sign-in, the Discord token, a free-text presence field and a single choice.
//
// Android drew UIAlertController by hand — a 270 pt frosted card, centred title and message, the
// fields, then full-width stacked actions between hairlines — because Material had nothing like it.
// SwiftUI's `.alert` can't keep itself open while a sign-in runs, show an error in place of its
// message, or carry a detail line and a tick per choice, so the same card is drawn here with the
// real material. It is shown in a transparent full-screen cover so its scrim covers the tab bar and
// the mini player, as Android hosted it at the activity's root for the same reason.

/// Android `ALERT_WIDTH`: the system alert's own width.
private let alertWidth: CGFloat = 270
/// Android `ACTION_HEIGHT`.
private let actionHeight: CGFloat = 44

/// Which account alert is open. One slot per screen, like MainActivity's `discordDialog`.
enum AccountAlert: String, Identifiable, Hashable {
    case listenBrainzToken
    case lastfmLogin
    case discordToken
    case discordStatus
    case discordActivityType
    case discordActivityName
    case discordButton1
    case discordButton2

    var id: String { rawValue }
}

extension View {
    /// Presents `content` as a frosted alert over everything while `alert` is non-nil.
    ///
    /// The cover itself appears without the sheet slide (`presentAccountAlert` / the card's own
    /// dismissal turn that off); the card fades and scales in on its own, as UIAlertController does.
    func accountAlert<Content: View>(
        _ alert: Binding<AccountAlert?>,
        @ViewBuilder content: @escaping (AccountAlert) -> Content
    ) -> some View {
        fullScreenCover(item: alert) { which in
            content(which)
                .presentationBackground(.clear)
        }
    }
}

/// Changes an alert slot without the full-screen cover's slide.
@MainActor
func setAccountAlert(_ binding: Binding<AccountAlert?>, _ value: AccountAlert?) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { binding.wrappedValue = value }
}

/// The scrim and the frosted card. Tapping the scrim dismisses (Android's `AlertScaffold`), unless
/// `dismissible` is false while work is in flight.
struct FrostedAlertCard<Content: View>: View {
    var dismissible = true
    let onDismiss: () -> Void
    @ViewBuilder var content: () -> Content

    @Environment(AppSettings.self) var settings
    @State private var shown = false
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 0.28 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { if dismissible { onDismiss() } }
                .accessibilityHidden(true)
            VStack(spacing: 0, content: content)
                .frame(width: alertWidth)
                .background {
                    if settings.reduceDynamicBlur {
                        Color(.secondarySystemBackground)
                    } else {
                        Rectangle().fill(.regularMaterial)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .scaleEffect(shown || reduceMotion ? 1 : 1.12)
                .opacity(shown ? 1 : 0)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
        }
        .accessibilityAction(.escape) { if dismissible { onDismiss() } }
    }
}

/// The centred title and the message (or an error in its place, in red) at the top of the card.
struct AlertHeader: View {
    let title: String
    var message: String?
    var isError = false

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(isError ? Color.red : Color.primary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The hairline between the card's sections.
struct AlertRule: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(height: 1 / UIScreen.main.scale)
            .accessibilityHidden(true)
    }
}

/// One full-width stacked action. The emphasised one is semibold, a destructive one red; disabled
/// actions grey out.
struct AlertAction: View {
    let label: String
    var emphasised = false
    var destructive = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(emphasised ? .body.weight(.semibold) : .body)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: actionHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(AlertActionStyle(destructive: destructive))
        .disabled(!enabled)
    }
}

private struct AlertActionStyle: ButtonStyle {
    let destructive: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? (destructive ? Color.red : Color.accentColor) : Color.accentColor.opacity(0.4))
            // iOS washes the whole row instead of drawing a ripple inside it.
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : 0))
    }
}

/// The rounded field inside the card (Android `PillTextField`).
struct AlertTextField: View {
    let placeholder: String
    @Binding var text: String
    var isSecure = false
    var enabled = true
    var contentType: UITextContentType?
    var submitLabel: SubmitLabel = .done
    var onSubmit: () -> Void = {}

    var body: some View {
        Group {
            if isSecure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textContentType(contentType)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(submitLabel)
        .onSubmit(onSubmit)
        .disabled(!enabled)
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// One option of a single-choice alert: its label, an optional detail line, and a tick on the
/// current one (Android `ChoiceRow`, ticked like LyricsSourcesDialog rather than with radios).
struct AlertChoiceRow: View {
    let label: String
    var detail: String?
    let checked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    // Explicit label colours: inside the action style `.primary` would resolve to
                    // the accent the actions are tinted with (Android: onSurface, and 55 % of it).
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Color(.label).opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: actionHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(AlertActionStyle(destructive: false))
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// The padded block holding the header and fields (Android: 16 pt sides, 19 pt top and bottom).
struct AlertBody<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 16)
            .padding(.vertical, 19)
    }
}
