import BitChordCore
import ListenTogether
import SwiftUI
import UIKit

// Ports ui/screens/ListenTogetherScreen.kt and the part of MainActivity.kt that places it: the
// page under a top bar whose trailing slot reads the party server's round
// trip, the sign-in row when signed out, then either the landing (no party) or the party itself
// (code, now playing, members, leave, activity), the page's error line, and the custom server row
// last. The server editor (PartyServerEditor.kt) and the invite server-switch dialog are mounted
// here too.
//
// Android's SettingsGroup/SettingsRow are iOS's grouped list sections and rows, so the page is an
// inset-grouped List.

/// One party, one code, up to ten signed-in devices.
struct ListenTogetherScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ListenTogetherPage(service: service)
    }

    var service: ListenTogetherService {
        #if DEBUG
            if let demo = SocialDebugLaunch.partyService { return demo }
        #endif
        return LiveListenTogetherService(app: app)
    }
}

/// The page over any ``ListenTogetherService`` (the live one, or a fake in tests).
struct ListenTogetherPage: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    @State var model: ListenTogetherModel
    @State private var editingServer = false
    #if DEBUG
        @State private var debugMembers = false
    #endif

    init(service: ListenTogetherService) {
        _model = State(initialValue: ListenTogetherModel(service: service))
    }

    var body: some View {
        @Bindable var model = model
        List {
            if !model.signedIn {
                Section {
                    PartyRow(symbol: "person.crop.circle.badge.plus", title: tr(.signIn), subtitle: tr(.notSignedIn)) {
                        router.present(.googleSignIn)
                    }
                    .accessibilityIdentifier("party.signIn")
                } footer: {
                    Text(tr(.listenTogetherSignInFooter))
                }
            }

            if !model.inParty {
                Section {
                    PartyLanding(
                        avatarUrl: model.myAvatarUrl, enabled: model.canStart && !model.busy,
                        onCreate: model.openCreate, onJoin: model.openJoin
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } else {
                InAPartySections(model: model, onCopy: copyCode(toast: false))
                if !model.activity.isEmpty {
                    PartyActivitySection(entries: model.activity)
                }
            }

            if let message = model.pageError {
                Section {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("party.error")
                }
            }

            // Last, and empty by default: nobody setting up a party needs to think about an
            // address, so this is where somebody running their own server comes looking.
            Section {
                customServerRow
            } header: {
                Text(tr(.listenTogetherCustomServer))
            } footer: {
                Text(tr(.listenTogetherCustomServerFooter))
            }
        }
        .listStyle(.insetGrouped)
        .adaptiveScrollEdgeEffect(.top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            partyPingToolbarItem
        }
        .sheet(item: $model.sheet, onDismiss: sheetClosed) { sheet in
            sheetContent(sheet)
                .fittedSheet()
        }
        .alert(
            serverSwitchTitle, isPresented: serverSwitchPresented, presenting: model.pendingServerSwitch
        ) { _ in
            Button(tr(.listenTogetherCustomServerSwitchAndJoin)) {
                Task { await model.acceptServerSwitch() }
            }
            .keyboardShortcut(.defaultAction)
            Button(tr(.cancel), role: .cancel) { model.declineServerSwitch() }
        } message: { pending in
            Text(
                pending.isSwitchToOfficial
                    ? tr(.listenTogetherOfficialServerDialogMessage(pending.code))
                    : tr(.listenTogetherCustomServerDialogMessage(pending.server, pending.code)))
        }
        .fullScreenCover(isPresented: $editingServer) {
            PartyServerEditor(service: model.service) { toast in
                setEditingServer(false)
                if let toast { player.notice = QueueNotice(message: toast, symbol: nil) }
                Task { await model.refreshServer() }
            }
            .presentationBackground(.clear)
        }
        .task {
            await model.appeared()
            #if DEBUG
                await openDebugTarget()
            #endif
        }
        #if DEBUG
            .background {
                Color.clear.sheet(isPresented: $debugMembers) {
                    PartyMembersDrawer(session: model.state) {}
                }
            }
        #endif
        // Runs on appearing too, so this is also where an invite that opened the page is taken.
        .task(id: model.signedIn) { await takeInvite() }
        .onChange(of: router.pendingPartyInvite) { Task { await takeInvite() } }
        .task {
            // The top bar's ping line stays current while the page is looked at: every 10 s, the
            // interval Android's health monitor uses while this screen is active.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                await model.refreshServer()
            }
        }
    }

    // MARK: Parts

    private var customServerRow: some View {
        Button {
            setEditingServer(true)
        } label: {
            HStack(spacing: 14) {
                PartyRowIcon(symbol: "server.rack")
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr(.listenTogetherCustomServer))
                        .foregroundStyle(.primary)
                    Text(model.customServer.isEmpty ? tr(.listenTogetherUsingDefault) : model.customServer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !model.customServer.isEmpty {
                        ServerConnectionLine(connection: model.connection)
                    }
                }
                Spacer(minLength: 8)
                if model.busy {
                    ProgressView()
                } else {
                    Image(systemName: AppSymbol.chevronRight)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .flipsForRightToLeftLayoutDirection(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Locked while in a party: changing the address under a live membership would leave this
        // device holding a token for a server it no longer talks to.
        .disabled(model.inParty || model.busy)
        .opacity(model.inParty || model.busy ? 0.5 : 1)
        .accessibilityIdentifier("party.customServer")
    }

    @ViewBuilder
    private func sheetContent(_ sheet: PartySheet) -> some View {
        switch sheet {
        case .create:
            CreatePartySheet(model: model)
        case .joinCode:
            JoinPartySheet(model: model)
        case .confirm(let preview, let server):
            JoinConfirmSheet(model: model, preview: preview, server: server)
        case .invite:
            let code = model.state.code ?? ""
            InviteSheet(
                code: code, link: model.inviteLink(for: code), shareMessage: model.shareMessage ?? "",
                onCopyCode: copyCode(toast: true))
        }
    }

    /// The editor is an alert, not a page: it fades in over the window rather than sliding up, so
    /// the cover itself is presented without its slide.
    private func setEditingServer(_ value: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { editingServer = value }
    }

    private func sheetClosed() {
        // Closed by a swipe with its message unread is still read.
        model.failure = nil
    }

    func copyCode(toast: Bool) -> () -> Void {
        {
            UIPasteboard.general.string = model.state.code
            Haptics.shared.play(.select)
            if toast { player.notice = QueueNotice(message: tr(.copyCode), symbol: nil) }
        }
    }

    @ToolbarContentBuilder
    private var partyPingToolbarItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) {
                ServerPing(connection: model.connection)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                ServerPing(connection: model.connection)
            }
        }
    }

    private var serverSwitchTitle: String {
        model.pendingServerSwitch?.isSwitchToOfficial == true
            ? tr(.listenTogetherOfficialServerDialogTitle)
            : tr(.listenTogetherCustomServerDialogTitle)
    }

    private var serverSwitchPresented: Binding<Bool> {
        Binding(
            get: { model.pendingServerSwitch != nil },
            set: { if !$0 { model.declineServerSwitch() } })
    }

    #if DEBUG
        /// `-socialOpen …` (see ``SocialDebugLaunch``).
        private func openDebugTarget() async {
            switch SocialDebugLaunch.open {
            case "create": model.openCreate()
            case "join":
                model.openJoin()
                model.setCode("K7Q2")
            case "confirm": await model.openPartyPreview(code: "K7Q2XD", server: nil)
            case "invite": model.openInvite()
            case "editor": setEditingServer(true)
            case "members": debugMembers = true
            default: break
            }
        }
    #endif

    /// A party invite from a link, handed over by the router. Kept waiting (code filled in) while a
    /// signed-out device signs in.
    private func takeInvite() async {
        guard let invite = router.pendingPartyInvite else { return }
        if await model.handleInvite(code: invite.code, server: invite.server) {
            router.pendingPartyInvite = nil
        }
    }
}
