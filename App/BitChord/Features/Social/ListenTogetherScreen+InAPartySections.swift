import BitChordCore
import ListenTogether
import SwiftUI
import UIKit

// MARK: - In a party

/// The code, what is playing, who is in, and the way out.
struct InAPartySections: View {
    @Bindable var model: ListenTogetherModel
    let onCopy: () -> Void

    var body: some View {
        let state = model.state
        Section {
            // Wide tracking: a string read out loud and typed by somebody else, not a word.
            Text(state.code ?? "")
                .font(.largeTitle)
                .tracking(8)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .accessibilityLabel(tr(.listenTogetherCode))
                .accessibilityValue((state.code ?? "").map(String.init).joined(separator: " "))
                .accessibilityIdentifier("party.code")
            PartyRow(symbol: "doc.on.doc", title: tr(.copyCode), action: onCopy)
            PartyRow(symbol: AppSymbol.share, title: tr(.share)) { model.openInvite() }
                .accessibilityIdentifier("party.share")
        } header: {
            Text(tr(.listenTogetherCode))
        } footer: {
            Text(tr(.listenTogetherCodeFooter))
        }

        PartyNowPlayingSection(model: model)

        Section {
            if model.isHost {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(.listenTogetherPartySize))
                        Text(tr(.listenTogetherHostControls))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    PartySizeStepper(
                        value: state.maxMembers, canDecrease: model.canShrinkParty,
                        canIncrease: model.canGrowParty, onChange: model.setPartySize)
                }
                .accessibilityIdentifier("party.size")
                Toggle(isOn: Binding(get: { state.hostOnlyControl }, set: model.setHostOnlyControl)) {
                    HStack(spacing: 14) {
                        PartyRowIcon(symbol: "lock.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr(.listenTogetherHostOnly))
                            Text(tr(.listenTogetherHostOnlySubtitle))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("party.hostOnly")
            }
            ForEach(state.members, id: \.memberId) { member in
                PartyMemberRow(
                    member: member, isYou: member.memberId == state.you?.memberId,
                    canKick: model.isHost && !member.isHost
                ) { model.kick(member) }
            }
        } header: {
            Text(tr(.listenTogetherListening(state.members.count, state.maxMembers)))
        } footer: {
            Text(tr(.listenTogetherMembersFooter(state.maxMembers)))
        }

        Section {
            PartyRow(
                symbol: "rectangle.portrait.and.arrow.right", title: tr(.listenTogetherLeave),
                subtitle: tr(.listenTogetherLeaveSubtitle)
            ) {
                Task { await model.leave() }
            }
            .accessibilityIdentifier("party.leave")
        }
    }
}

/// What the party is playing and where its playhead is right now — recomputed on a tick, because
/// that is the feature: two phones side by side should show the same number.
private struct PartyNowPlayingSection: View {
    let model: ListenTogetherModel
    @State private var positionMs: Int64 = 0

    var body: some View {
        let state = model.state
        let track = state.playback.track
        Section(tr(.listenTogetherNowPlaying)) {
            HStack(spacing: 14) {
                PartyRowIcon(symbol: AppSymbol.musicNote)
                VStack(alignment: .leading, spacing: 2) {
                    let displayTitle =
                        (track?.title.isEmpty == false ? track?.title : nil)
                        ?? tr(.listenTogetherNothingPlaying)
                    Text(displayTitle)
                        .lineLimit(1)
                    Text(PartyText.nowPlayingSubtitle(state, positionMs: positionMs))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("party.nowPlaying")
        }
        .task(id: "\(state.playback.seq)-\(state.playback.isPlaying)") {
            while !Task.isCancelled {
                positionMs = await model.service.partyPositionMs() ?? 0
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

/// One member: face, name (with "You"), "Away" while their socket is gone, and Host or the host's
/// Remove on the trailing edge.
private struct PartyMemberRow: View {
    let member: PartyMember
    let isYou: Bool
    let canKick: Bool
    let onKick: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // The member is one VoiceOver element; Remove stays a separate one. Combined into the
            // row, Remove became the row's default action, so double-tapping a name to hear it
            // read would have removed that person from the party.
            HStack(spacing: 14) {
                PartyFace(url: member.avatarUrl, name: member.displayName, size: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(member.displayName)
                            .lineLimit(1)
                        if isYou { PartyBadge(text: tr(.listenTogetherYou)) }
                    }
                    // "Away" rather than "offline": the server holds the slot through a grace period.
                    if !member.connected {
                        Text(tr(.listenTogetherAway))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if member.isHost {
                    PartyBadge(text: tr(.listenTogetherHost))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("party.member")
            if !member.isHost, canKick {
                Button(tr(.listenTogetherRemove), action: onKick)
                    .buttonStyle(.borderless)
                    .accessibilityLabel(tr(.listenTogetherRemove))
                    .accessibilityValue(member.displayName)
                    .accessibilityIdentifier("party.kick")
            }
        }
        .frame(minHeight: 36)
    }
}

/// The small pill Android's `Badge` draws after a name.
struct PartyBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

/// A log of who skipped what, in its own short scrolling box.
struct PartyActivitySection: View {
    let entries: [PartyActivity]

    var body: some View {
        Section {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        Text(PartyText.activityLine(entry))
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(height: 156)
            .accessibilityIdentifier("party.activity")
        } header: {
            Text(tr(.listenTogetherActivity))
        } footer: {
            Text(tr(.listenTogetherActivityFooter))
        }
    }
}

// MARK: - Rows and status

/// A settings row: glyph, title, optional subtitle, the whole row a button.
struct PartyRow: View {
    let symbol: String
    let title: String
    var subtitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                PartyRowIcon(symbol: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct PartyRowIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .foregroundStyle(Color.accentColor)
            .frame(width: 26)
            .accessibilityHidden(true)
    }
}

/// Whether the typed address is actually answering, under it (nothing for the built-in server —
/// the row already says "using the built-in one").
struct ServerConnectionLine: View {
    let connection: PartyServerConnectionState

    var body: some View {
        switch connection {
        case .checking:
            line(nil, tr(.listenTogetherServerChecking), .secondary, spinner: true)
        case .customOnline(let milliseconds):
            line("checkmark.icloud", tr(.listenTogetherStatusCustomOnline(Int(milliseconds))), .accentColor)
        case .customFallback(let milliseconds):
            line("icloud.slash", tr(.listenTogetherStatusCustomFallback(Int(milliseconds))), .red)
        case .offline:
            line("icloud.slash", tr(.listenTogetherStatusAllOffline), .red)
        case .defaultOnline:
            EmptyView()
        }
    }

    func line(_ symbol: String?, _ text: String, _ tint: Color, spinner: Bool = false) -> some View {
        HStack(spacing: 6) {
            if spinner {
                ProgressView().controlSize(.mini)
            } else if let symbol {
                Image(systemName: symbol).font(.caption)
            }
            Text(text).font(.caption).lineLimit(1)
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }
}

/// The top bar's trailing round-trip readout, scoped to this page: meaningful while coordinating a
/// party, noise anywhere else.
struct ServerPing: View {
    let connection: PartyServerConnectionState

    var body: some View {
        Group {
            switch connection {
            case .customFallback(let milliseconds):
                HStack(spacing: 4) {
                    Image(systemName: "icloud.slash")
                    Text(tr(.listenTogetherPing(Int(milliseconds))))
                }
                .foregroundStyle(.red)
                .accessibilityLabel(tr(.listenTogetherTopBarFallback(tr(.listenTogetherPing(Int(milliseconds))))))
            case .customOnline(let milliseconds), .defaultOnline(let milliseconds):
                Text(tr(.listenTogetherPing(Int(milliseconds))))
            case .checking:
                Text(tr(.listenTogetherServerChecking)).foregroundStyle(.secondary)
            case .offline:
                Text(tr(.listenTogetherServerOfflineDash)).foregroundStyle(.red)
            }
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .lineLimit(1)
        .accessibilityIdentifier("party.ping")
    }
}
