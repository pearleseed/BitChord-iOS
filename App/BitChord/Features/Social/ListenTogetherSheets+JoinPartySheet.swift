import BitChordCore
import ListenTogether
import SwiftUI

// MARK: - Join by code

/// Six characters, and the button that looks them up (a party to consider, not yet joined).
struct JoinPartySheet: View {
    @Bindable var model: ListenTogetherModel

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: tr(.listenTogetherJoin), subtitle: tr(.listenTogetherCodeHint))
            PartyCodeField(
                code: model.codeInput, enabled: model.canStart && !model.busy,
                onChange: model.setCode
            ) {
                Task { await model.submitCode() }
            }
            .padding(.top, 22)
            PartyPrimaryButton(
                title: model.busy ? tr(.listenTogetherJoining) : tr(.listenTogetherJoinAction),
                enabled: model.canStart && !model.busy && model.codeInput.count == PartyLimits.codeLength
            ) {
                Task { await model.submitCode() }
            }
            .padding(.top, 20)
            .accessibilityIdentifier("party.lookUp")
            SheetError(message: model.failure)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 16)
    }
}

/// The party code as six cells over one invisible field: six fields would mean six focus targets
/// to hand along on every keystroke, and a pasted code landing entirely in the first. Every cell
/// keeps a ring; only the one being typed into lights up, and only while the keyboard is up.
struct PartyCodeField: View {
    let code: String
    let enabled: Bool
    let onChange: @MainActor (String) -> Void
    let onSubmit: @MainActor () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        let characters = Array(code)
        ZStack {
            HStack(spacing: 8) {
                ForEach(0..<PartyLimits.codeLength, id: \.self) { index in
                    CodeCell(
                        character: index < characters.count ? characters[index] : nil,
                        active: focused && index == min(characters.count, PartyLimits.codeLength - 1),
                        enabled: enabled
                    )
                }
            }
            .accessibilityHidden(true)
            TextField("", text: Binding(get: { code }, set: onChange))
                .focused($focused)
                .disabled(!enabled)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .textContentType(.oneTimeCode)
                .submitLabel(.join)
                .onSubmit { if code.count == PartyLimits.codeLength { onSubmit() } }
                // Both invisible: the cells are where the typing shows up.
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(tr(.listenTogetherCode))
                .accessibilityValue(code.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("party.codeField")
        }
        .frame(height: 52)
        .onAppear { if enabled { focused = true } }
    }
}

private struct CodeCell: View {
    let character: Character?
    let active: Bool
    let enabled: Bool

    @Environment(\.prefersReducedMotion) var reduceMotion
    @Environment(\.scenePhase) var scenePhase
    @State private var caretVisible = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            shape.fill(Color(.tertiarySystemFill))
            shape.strokeBorder(active && enabled ? Color.accentColor : Color(.separator), lineWidth: 1.5)
            if let character {
                Text(String(character))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(enabled ? Color.primary : Color.secondary)
            } else if active && enabled {
                let blink = !reduceMotion && scenePhase == .active
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(width: 2, height: 22)
                    .opacity(!blink || caretVisible ? 1 : 0)
                    .task(id: blink) {
                        caretVisible = true
                        guard blink else { return }
                        while !Task.isCancelled {
                            do {
                                try await Task.sleep(for: .milliseconds(550))
                            } catch {
                                return
                            }
                            caretVisible.toggle()
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: active)
    }
}

// MARK: - Confirm

/// The faces already in a party, overlapped, with a count for the rest: three and a number, so the
/// row stays one width at two members and at ten.
struct MemberAvatarStack: View {
    let members: [PartyPreviewMember]
    let total: Int
    var faceSize: CGFloat = 52
    var shown = 3

    var body: some View {
        let faces = Array(members.prefix(shown))
        let extra = max(total - faces.count, 0)
        HStack(spacing: -12) {
            ForEach(Array(faces.enumerated()), id: \.offset) { _, member in
                PartyFace(url: member.avatarUrl, name: member.displayName, size: faceSize)
                    .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
            }
            if extra > 0 {
                Text(verbatim: "+\(extra)")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: faceSize, height: faceSize)
                    .background(Circle().fill(Color.accentColor))
                    .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The last step before a slot is committed: who is in there, and a way out that is not the back
/// gesture.
struct JoinConfirmSheet: View {
    @Bindable var model: ListenTogetherModel
    let preview: PartyPreview
    let server: String?

    var body: some View {
        VStack(spacing: 0) {
            MemberAvatarStack(members: preview.members, total: preview.memberCount)
            Text(
                preview.hostName.isEmpty
                    ? tr(.listenTogetherJoinQuestionUnnamed) : tr(.listenTogetherJoinQuestion(preview.hostName))
            )
            .font(.title2.weight(.bold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.top, 18)
            // Only when the server told us: a server with no preview endpoint answers with a code
            // and nothing else, and "0 of 5 listening" would be inventing a fact.
            if preview.memberCount > 0 {
                Label(tr(.listenTogetherListening(preview.memberCount, preview.maxMembers)), systemImage: "person.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 8)
            }
            NicknameRow(
                avatarUrl: model.myAvatarUrl,
                nickname: Binding(get: { model.nickname }, set: { model.setNickname($0) }),
                enabled: !model.busy
            )
            .padding(.top, 20)
            PartyPrimaryButton(title: joinTitle, enabled: !model.busy && !preview.isFull) {
                Task { await model.confirmJoin(preview, server: server) }
            }
            .padding(.top, 20)
            .accessibilityIdentifier("party.confirmJoin")
            SheetError(message: model.failure)
            Button {
                model.sheetDismissed()
            } label: {
                Text(tr(.listenTogetherNotNow))
                    .font(.headline.weight(.regular))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            Text(tr(.listenTogetherPreviewFooter))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 12)
    }

    private var joinTitle: String {
        if preview.isFull { return tr(.listenTogetherFull) }
        return model.busy ? tr(.listenTogetherJoining) : tr(.listenTogetherJoinAction)
    }
}

// MARK: - Invite

/// How somebody else gets in: a link to send, or a square to point a camera at — with the code
/// under it, because the square is useless on the phone the party was made on.
struct InviteSheet: View {
    let code: String
    let link: String
    let shareMessage: String
    let onCopyCode: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: tr(.listenTogetherInviteTitle))
            ShareLink(item: shareMessage) {
                PartyPrimaryLabel(title: tr(.listenTogetherShareLink), systemImage: "link")
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
            .accessibilityIdentifier("party.shareLink")
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr(.listenTogetherScanQr))
                    Text(tr(.listenTogetherScanQrSubtitle))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(action: onCopyCode) {
                        Text(code)
                            .font(.headline.weight(.bold))
                            .tracking(3)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                    .accessibilityLabel(tr(.copyCode))
                    .accessibilityValue(code)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PartyQRCode(content: link, size: 132)
            }
            .padding(.top, 24)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 16)
    }
}

// MARK: - Sizing

/// Sizes a sheet to its content, the way Android's ModalBottomSheet wraps its column: measured,
/// then handed to the detent.
///
/// In a scroll view that only scrolls when the content is taller than the screen: at the larger
/// accessibility text sizes (or a ten-member drawer) the detent tops out at the full height, and
/// the bottom of the sheet — the confirm sheet's footer, the drawer's Manage row — was cut off
/// with no way to reach it.
struct FittedSheet: ViewModifier {
    var useDefaultBackground = true
    @State var height: CGFloat = 320

    func body(content: Content) -> some View {
        base(content: content)
    }

    @ViewBuilder
    private func base(content: Content) -> some View {
        let sheet = ScrollView(.vertical) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    height = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        if useDefaultBackground {
            sheet.adaptiveSheetBackground()
        } else {
            sheet
        }
    }
}

extension View {
    func fittedSheet(useDefaultBackground: Bool = true) -> some View {
        modifier(FittedSheet(useDefaultBackground: useDefaultBackground))
    }
}
