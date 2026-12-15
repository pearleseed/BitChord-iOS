import BitChordCore
import Replay
import SwiftUI

// Ports ui/screens/DriveBackupScreen.kt: the Settings row + Google Drive backup management page.

/// Settings → Your data's entry into Google Drive backup.
struct DriveBackupSettingsRow: View {
    @Environment(AppModel.self) private var app
    let action: () -> Void

    var body: some View {
        let state = app.driveBackup.settings
        SettingsRow(
            symbol: "icloud",
            title: L10n.driveBackupTitle,
            subtitle: L10n.driveBackupRowSubtitle,
            value: Self.summaryValue(for: state),
            action: action
        )
    }

    static func summaryValue(for state: DriveBackupSettings) -> String {
        if state.account == nil { return L10n.off }
        if state.needsSignIn { return L10n.driveSignInAgain }
        if state.needsDevice { return L10n.driveDeviceNotSet }
        return state.frequency.settingsLabel
    }
}

/// Settings → Your data → Google Drive backup.
struct DriveBackupScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router

    @State private var confirmDisconnect = false
    @State private var deviceToRemove: RemoteDevice?
    @State private var renaming = false
    @State private var renameDraft = ""

    var body: some View {
        let drive = app.driveBackup
        let state = drive.settings
        let progress = drive.progress
        let running = progress != .idle
        let connected = state.account != nil
        let ready = connected && !state.needsDevice

        List {
            if !drive.isAvailable {
                SettingsGroup(footer: L10n.driveBackupUnavailableFooter, topSpacing: 16) {
                    SettingsRow(symbol: "icloud.slash", title: L10n.driveBackupUnavailable)
                }
            } else {
                // ---- Last sync & live progress ----
                SettingsGroup(topSpacing: 16) {
                    SettingsRow(
                        symbol: state.lastSyncAt > 0 && state.lastError == nil ? "checkmark.icloud" : "icloud",
                        title: L10n.driveSyncLast,
                        subtitle: running ? nil : Self.statusSubtitle(result: drive.result, lastError: state.lastError)
                    ) {
                        Text(
                            state.lastSyncAt > 0
                                ? Self.formatTimestamp(state.lastSyncAt)
                                : L10n.driveBackupNever
                        )
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    if case .running(let step) = progress {
                        DriveProgressRow(step: step)
                    }
                }

                // ---- Sync now action ----
                Section {
                    Button {
                        drive.clearResult()
                        if state.needsSignIn {
                            Task {
                                await drive.signIn { drive.syncNow() }
                            }
                        } else {
                            drive.syncNow()
                        }
                    } label: {
                        Text(L10n.driveSyncNow)
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || running || drive.isAuthorizing)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                }

                // ---- Google account ----
                SettingsGroup(
                    header: L10n.driveAccountHeader,
                    footer: drive.connectError.map(L10n.driveConnectFailed)
                ) {
                    accountRow(drive: drive, state: state, running: running)
                }

                // ---- This phone ----
                if connected {
                    SettingsGroup(
                        header: L10n.driveThisPhoneHeader,
                        footer: state.forkedTo.map(L10n.driveForkedNotice)
                    ) {
                        if state.needsDevice {
                            SettingsRow(
                                symbol: "exclamationmark.triangle",
                                title: L10n.driveChooseDevice,
                                subtitle: L10n.driveChooseDeviceSubtitle,
                                enabled: !running
                            ) {
                                router.open(.driveDevices)
                            }
                        } else {
                            SettingsRow(
                                symbol: "iphone",
                                title: state.identity.deviceName,
                                subtitle: L10n.driveThisPhoneSubtitle,
                                value: L10n.driveRename,
                                enabled: !running
                            ) {
                                drive.dismissForkNotice()
                                renameDraft = state.identity.deviceName
                                renaming = true
                            }
                        }
                    }
                }

                // ---- Auto sync schedule ----
                SettingsGroup(
                    header: L10n.driveAutoSyncHeader,
                    footer: L10n.driveAutoSyncFooter
                ) {
                    ForEach(BackupFrequency.allCases) { option in
                        Button {
                            Haptics.shared.play(.tick)
                            drive.setFrequency(option)
                        } label: {
                            HStack {
                                Text(option.settingsLabel)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if state.frequency == option {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SettingsRowButtonStyle())
                        .disabled(!ready)
                        .opacity(ready ? 1 : 0.45)
                        .accessibilityAddTraits(state.frequency == option ? .isSelected : [])
                    }
                }

                SettingsGroup {
                    SettingsToggleRow(
                        symbol: "antenna.radiowaves.left.and.right",
                        title: L10n.driveOverCellular,
                        subtitle: L10n.driveOverCellularSubtitle,
                        enabled: ready,
                        isOn: Binding(
                            get: { state.overCellular },
                            set: { drive.setOverCellular($0) }
                        )
                    )
                }

                // ---- Devices in Drive ----
                if connected && !state.needsSignIn {
                    SettingsGroup(
                        header: L10n.driveDevicesHeader,
                        footer: L10n.driveDevicesFooter
                    ) {
                        devicesRows(drive: drive, state: state, running: running)
                    }
                }

                // ---- Restore ----
                SettingsGroup(
                    header: L10n.driveRestoreHeader,
                    footer: L10n.driveBackupFooter
                ) {
                    SettingsRow(
                        symbol: "arrow.down.doc",
                        title: L10n.driveRestoreAsTitle,
                        subtitle: connected ? L10n.driveRestoreAsSubtitle : L10n.driveRestoreConnectFirst,
                        enabled: connected && !state.needsSignIn && !running
                    ) {
                        router.open(.driveDevices)
                    }
                }
            }
        }
        .settingsGroupList()
        .navigationTitle(L10n.driveBackupTitle)
        .navigationBarTitleDisplayMode(.large)
        .task(id: state.account) {
            if state.account != nil && !state.needsSignIn {
                await drive.refreshDevices()
            }
        }
        .alert(L10n.driveDisconnectConfirmTitle, isPresented: $confirmDisconnect) {
            Button(L10n.disconnect, role: .destructive) { drive.disconnect() }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.driveDisconnectConfirmBody)
        }
        .alert(
            deviceToRemove.map { L10n.driveRemoveConfirmTitle($0.name) } ?? "",
            isPresented: Binding(
                get: { deviceToRemove != nil },
                set: { if !$0 { deviceToRemove = nil } }
            ),
            presenting: deviceToRemove
        ) { target in
            Button(L10n.delete, role: .destructive) {
                drive.remove(device: target)
                deviceToRemove = nil
            }
            Button(L10n.cancel, role: .cancel) { deviceToRemove = nil }
        } message: { target in
            let isMine = target.deviceId == state.identity.deviceId
            Text(isMine ? L10n.driveDeleteMineBody : L10n.driveRemoveConfirmBody)
        }
        .alert(L10n.driveRenameTitle, isPresented: $renaming) {
            TextField(L10n.driveThisPhone, text: $renameDraft)
            Button(L10n.driveRename) { drive.rename(renameDraft) }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.driveRenameMessage)
        }
    }

    @ViewBuilder
    private func accountRow(drive: DriveBackupSession, state: DriveBackupSettings, running: Bool) -> some View {
        if let account = state.account {
            if state.needsSignIn {
                SettingsRow(
                    symbol: "exclamationmark.triangle",
                    title: account,
                    subtitle: L10n.driveSignInAgainSubtitle,
                    value: L10n.driveSignInAgain,
                    enabled: !drive.isAuthorizing
                ) {
                    Task { await drive.signIn() }
                }
            } else {
                SettingsRow(
                    symbol: "person.crop.circle",
                    title: state.accountName ?? account,
                    subtitle: state.accountName != nil ? account : nil,
                    value: L10n.disconnect,
                    enabled: !running
                ) {
                    confirmDisconnect = true
                }
            }
        } else {
            SettingsRow(
                symbol: "person.crop.circle",
                title: L10n.driveConnect,
                subtitle: L10n.driveConnectSubtitle,
                enabled: !drive.isAuthorizing
            ) {
                Task {
                    await drive.signIn {
                        if drive.settings.needsDevice {
                            router.open(.driveDevices)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func devicesRows(drive: DriveBackupSession, state: DriveBackupSettings, running: Bool) -> some View {
        switch drive.devices {
        case .unknown, .checking:
            SettingsRow(symbol: "icloud", title: L10n.driveDevicesChecking) {
                ProgressView()
            }
        case .failed(let message):
            SettingsRow(
                symbol: "exclamationmark.circle",
                title: L10n.driveDevicesFailed(message)
            ) {
                Task { await drive.refreshDevices() }
            }
        case .loaded(let list):
            if list.isEmpty {
                SettingsRow(symbol: "icloud", title: L10n.driveDevicesNone)
            } else {
                ForEach(list) { device in
                    let isMine = device.deviceId == state.identity.deviceId
                    SettingsRow(
                        symbol: "iphone",
                        title: device.name,
                        subtitle: Self.describe(device: device),
                        value: isMine ? L10n.driveThisPhone : nil,
                        enabled: !running
                    ) {
                        deviceToRemove = device
                    }
                }
            }
        }
    }

    // MARK: - Formatting helpers

    static func statusSubtitle(result: DriveBackupResult?, lastError: String?) -> String? {
        switch result {
        case .restored(let summary, let device):
            return L10n.driveRestoreAsDone(device, SettingsBackup.countOfMonths(summary.months))
        case .failed(let message, let restoring):
            return restoring ? L10n.driveRestoreFailed(message) : L10n.driveSyncFailed(message)
        case .synced:
            return L10n.driveSyncDone
        case nil:
            return lastError.map(L10n.driveSyncFailed)
        }
    }

    static func describe(device: RemoteDevice) -> String {
        var parts: [String] = []
        if device.updatedAt > 0 {
            parts.append(L10n.driveDeviceSynced(formatTimestamp(device.updatedAt)))
        }
        parts.append(L10n.listeningMonthCount(device.months))
        if device.sizeBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: device.sizeBytes, countStyle: .file)
            parts.append(formatted)
        }
        return parts.joined(separator: " · ")
    }

    static func formatTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1_000)
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(LanguageBundle.locale))
    }
}

/// Progress indicator row shown beneath Last sync while a Drive sync or restore runs.
private struct DriveProgressRow: View {
    let step: DriveSyncStep

    var body: some View {
        let info = Self.describe(step)
        VStack(alignment: .leading, spacing: 8) {
            Text(info.label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let fraction = info.fraction {
                ProgressView(value: fraction)
                    .tint(Color.accentColor)
            } else {
                ProgressView()
                    .tint(Color.accentColor)
            }
        }
        .padding(.vertical, 4)
    }

    static func describe(_ step: DriveSyncStep) -> (label: String, fraction: Double?) {
        switch step {
        case .preparing:
            return (L10n.driveSyncPreparing, nil)
        case .uploading(let done, let total):
            let clampedTotal = max(total, 1)
            let current = min(max(done + 1, 1), clampedTotal)
            let base = L10n.driveSyncUploading(current, clampedTotal)
            if total > 0 {
                let fraction = min(max(Double(done) / Double(total), 0), 1)
                return ("\(base) · \(Int(fraction * 100))%", fraction)
            }
            return (base, nil)
        case .downloading(let device, let done, let total):
            let clampedTotal = max(total, 1)
            let current = min(max(done + 1, 1), clampedTotal)
            let base = L10n.driveSyncDownloading(device, current, clampedTotal)
            if total > 0 {
                let fraction = min(max(Double(done) / Double(total), 0), 1)
                return ("\(base) · \(Int(fraction * 100))%", fraction)
            }
            return (base, nil)
        case .restoring:
            return (L10n.driveBackupRestoring, nil)
        }
    }
}

extension BackupFrequency {
    var settingsLabel: String {
        switch self {
        case .off: return L10n.off
        case .daily: return L10n.driveFrequencyDaily
        case .weekly: return L10n.driveFrequencyWeekly
        case .monthly: return L10n.driveFrequencyMonthly
        }
    }
}
