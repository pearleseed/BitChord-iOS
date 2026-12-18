import BitChordCore
import ListenTogether
import SwiftUI

// Ports ui/screens/ListenTogetherSheets.kt: the landing (this device's face lit from behind, Create
// and Join), the create sheet (name and size), the join sheet (six cells), the confirm sheet (who
// is in there), the invite sheet (a link and a square), and PartyCodeField from
// ListenTogetherScreen.kt.

// MARK: - Landing

/// This device's own face, lit from behind: one blurred circle that breathes on two offset periods,
/// so the rise and the fade never turn over together — light moving rather than a pulse.
struct GlowingAvatar: View {
    let url: String?
    var size: CGFloat = 104

    @Environment(\.prefersReducedMotion) var reduceMotion
    @Environment(\.scenePhase) var scenePhase

    var body: some View {
        let paused = reduceMotion || scenePhase != .active
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
                // Keep the two periods independent and redraw only the halo.
                let time = context.date.timeIntervalSinceReferenceDate
                let scale = paused ? 1 : 1.03 - 0.11 * cos(time * .pi / 2.6)
                let intensity = paused ? 0.4 : 0.475 - 0.125 * cos(time * .pi / 3.4)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.35), .clear],
                            center: .center, startRadius: 0, endRadius: size * 0.875
                        )
                    )
                    .frame(width: size * 1.75, height: size * 1.75)
                    .blur(radius: 28)
                    .scaleEffect(scale)
                    .opacity(intensity)
            }
            PartyFace(url: url, name: nil, size: size, symbolScale: 0.45)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 2))
        }
        .frame(width: size * 2.1, height: size * 2.1)
        .accessibilityHidden(true)

    }
}

/// A round face: the picture, else the initial, else a person glyph.
struct PartyFace: View {
    let url: String?
    let name: String?
    var size: CGFloat
    var symbolScale: CGFloat = 0.5
    var background: Color = Color(.secondarySystemFill)
    @ScaledMetric private var scaledInitialSize: CGFloat
    @ScaledMetric private var scaledSymbolSize: CGFloat

    init(
        url: String?,
        name: String?,
        size: CGFloat,
        symbolScale: CGFloat = 0.5,
        background: Color = Color(.secondarySystemFill)
    ) {
        self.url = url
        self.name = name
        self.size = size
        self.symbolScale = symbolScale
        self.background = background
        _scaledInitialSize = ScaledMetric(wrappedValue: size * 0.4, relativeTo: .body)
        _scaledSymbolSize = ScaledMetric(wrappedValue: size * symbolScale, relativeTo: .body)
    }

    var body: some View {
        ZStack {
            Circle().fill(background)
            if let url {
                ArtworkImage(url: URL(string: url), cornerRadius: size / 2, placeholderSymbol: "person.fill")
            } else if let name, !name.isEmpty {
                Text(PartyText.initial(name))
                    .font(.system(size: scaledInitialSize, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: scaledSymbolSize))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// What the page is when there is no party yet. Two doors, not equals: creating is the common case
/// and gets the filled button; joining is for somebody who already has a code.
struct PartyLanding: View {
    let avatarUrl: String?
    let enabled: Bool
    let onCreate: () -> Void
    let onJoin: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GlowingAvatar(url: avatarUrl)
            Text(tr(.listenTogetherLandingTitle))
                .font(.system(.title, design: .default, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.top, 20)
            Text(tr(.listenTogetherLandingSubtitle))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            PartyPrimaryButton(title: tr(.listenTogetherCreateAction), enabled: enabled, action: onCreate)
                .padding(.top, 28)
                .accessibilityIdentifier("party.create")
            Button(action: onJoin) {
                Text(tr(.listenTogetherJoinExisting))
                    .font(.headline.weight(.regular))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .padding(.top, 6)
            .accessibilityIdentifier("party.join")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }
}

/// The filled, capsule-shaped action every party sheet leads with. Drawn rather than
/// `.borderedProminent`, whose disabled state goes near-black on a dark sheet; this one dims.
struct PartyPrimaryButton: View {
    let title: String
    var systemImage: String?
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PartyPrimaryLabel(title: title, systemImage: systemImage, enabled: enabled)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct PartyPrimaryLabel: View {
    let title: String
    var systemImage: String?
    var enabled = true
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let base = HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title)
        }
        .font(.headline)
        .foregroundStyle(.white.opacity(enabled ? 1 : 0.7))
        .frame(maxWidth: .infinity, minHeight: 52)

        if #available(iOS 26.0, *), !reduceTransparency, settings?.reduceDynamicBlur != true {
            base
                .background(Color.accentColor.opacity(enabled ? 0.78 : 0.35), in: Capsule())
                .glassEffect(.regular.tint(Color.accentColor).interactive(enabled), in: Capsule())
                .contentShape(Capsule())
        } else {
            base
                .background(Color.accentColor.opacity(enabled ? 1 : 0.35), in: Capsule())
                .contentShape(Capsule())
        }
    }
}

// MARK: - Sheet parts

/// The shared head of every sheet here: a title, and an optional line under it.
struct SheetHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// Why the last attempt from this sheet did not work, said next to the control that produced it.
struct SheetError: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .accessibilityIdentifier("party.sheetError")
        }
    }
}

/// The avatar and the nickname field, side by side (Android's PillTextField in the sheets).
struct NicknameRow: View {
    let avatarUrl: String?
    @Binding var nickname: String
    var enabled = true

    var body: some View {
        HStack(spacing: 14) {
            PartyFace(url: avatarUrl, name: nil, size: 40)
                .accessibilityHidden(true)
            TextField(tr(.listenTogetherNicknameHint), text: $nickname)
                .submitLabel(.done)
                .textInputAutocapitalization(.words)
                .disabled(!enabled)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .accessibilityIdentifier("party.nickname")
        }
        Text(tr(.partyIdentityDisclosure))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

/// The −/number/+ stepper Android drew with two text buttons.
struct PartySizeStepper: View {
    let value: Int
    let canDecrease: Bool
    let canIncrease: Bool
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: canDecrease) { onChange(value - 1) }
            Text("\(value)")
                .font(.headline.monospacedDigit())
                .frame(minWidth: 32)
            stepButton("plus", enabled: canIncrease) { onChange(value + 1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(.listenTogetherPartySize))
        .accessibilityValue("\(value)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if canIncrease { onChange(value + 1) }
            case .decrement: if canDecrease { onChange(value - 1) }
            @unknown default: break
            }
        }
    }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
        .disabled(!enabled)
    }
}

// MARK: - Create

/// Name and size, asked once before a party exists (both can be changed afterwards).
struct CreatePartySheet: View {
    @Bindable var model: ListenTogetherModel

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: tr(.listenTogetherCreate), subtitle: tr(.listenTogetherCreateSheetSubtitle))
            NicknameRow(
                avatarUrl: model.myAvatarUrl,
                nickname: Binding(get: { model.nickname }, set: { model.setNickname($0) }),
                enabled: model.canStart
            )
            .padding(.top, 22)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr(.listenTogetherPartySize))
                    Text(tr(.listenTogetherPartySizeSubtitle))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                PartySizeStepper(
                    value: model.maxMembers,
                    canDecrease: model.canStart && model.maxMembers > 2,
                    canIncrease: model.canStart && model.maxMembers < PartyLimits.maxMembers,
                    onChange: model.setNewPartySize)
            }
            .padding(.top, 18)
            PartyPrimaryButton(
                title: model.busy ? tr(.listenTogetherCreating) : tr(.listenTogetherCreateAction),
                enabled: model.canStart && !model.busy
            ) {
                Task { await model.createParty() }
            }
            .padding(.top, 24)
            .accessibilityIdentifier("party.createConfirm")
            SheetError(message: model.failure)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 12)
    }
}
