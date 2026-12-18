import BitChordCore
import ListenTogether
import SwiftUI

/// Shows party members and a shortcut to the full Listen Together page.
struct ListenTogetherMembersSheet: View {
    @Environment(AppModel.self) private var app
    /// Drills into the full Listen Together page. Defaults to closing the player and pushing it.
    var onManage: (() -> Void)?

    var body: some View {
        PartyMembersDrawer(session: sessionState, onManage: onManage ?? openManage)
    }

    private var sessionState: PartySessionState {
        #if DEBUG
            if let demo = SocialDebugLaunch.partyService { return demo.state }
        #endif
        return app.listenTogether.state
    }

    private func openManage() {
        app.router.nowPlaying.close()
        app.router.open(.listenTogether)
    }
}

/// The drawer's content over a party state (testable without an app).
struct PartyMembersDrawer: View {
    let session: PartySessionState
    let onManage: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr(.listenTogether))
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 14)
            VStack(spacing: 6) {
                ForEach(session.members, id: \.memberId) { member in
                    MemberDrawerRow(member: member, isYou: member.memberId == session.you?.memberId)
                }
            }
            ManageRow(code: session.code) {
                Haptics.shared.play(.select)
                dismiss()
                onManage()
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .fittedSheet(useDefaultBackground: false)
        .playerSheetStyle()
    }

    /// The line under a member's name: Host / You, else Away, else Host.
    static func subtitle(for member: PartyMember, isYou: Bool) -> String? {
        if isYou && member.isHost { return tr(.listenTogetherHost) }
        if isYou { return tr(.listenTogetherYou) }
        if !member.connected { return tr(.listenTogetherAway) }
        if member.isHost { return tr(.listenTogetherHost) }
        return nil
    }
}

private let drawerRowShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

/// One member; the row that is you is lit, the way the output picker lights the playing route.
private struct MemberDrawerRow: View {
    let member: PartyMember
    let isYou: Bool

    var body: some View {
        HStack(spacing: 13) {
            PartyFace(url: member.avatarUrl, name: member.displayName, size: 40, background: .white.opacity(0.08))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName)
                    .font(.body.weight(isYou ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(isYou ? 1 : 0.85))
                    .lineLimit(1)
                if let subtitle = PartyMembersDrawer.subtitle(for: member, isYou: isYou) {
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.white.opacity(isYou ? 0.10 : 0.05), in: drawerRowShape)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("partyDrawer.member")
    }
}

/// Through to the full Listen Together page.
private struct ManageRow: View {
    let code: String?
    let action: () -> Void

    var body: some View {
        let row = HStack(spacing: 13) {
            Image(systemName: AppSymbol.settings)
                .font(.body)
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 40, height: 40)
                .background(Circle().fill(.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(.listenTogetherManage))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                if let code {
                    Text(tr(.listenTogetherInParty(code)))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: AppSymbol.chevronRight)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.35))
                .flipsForRightToLeftLayoutDirection(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)

        if #available(iOS 26.0, *) {
            Button(action: action) {
                row
                    .modifier(
                        ControlSurface(
                            shape: drawerRowShape,
                            legacy: .ultraThinMaterial,
                            interactive: true,
                            glassStyle: .clear,
                            clearBackdropOpacity: 0.14
                        )
                    )
                    .contentShape(drawerRowShape)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("partyDrawer.manage")
        } else {
            Button(action: action) {
                row
                    .background(.white.opacity(0.05), in: drawerRowShape)
                    .contentShape(drawerRowShape)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("partyDrawer.manage")
        }
    }
}
