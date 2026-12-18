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
            title: tr(.driveBackupTitle),
            subtitle: ReplayFeature.isEnabled ? tr(.driveBackupRowSubtitle) : nil,
            value: Self.summaryValue(for: state),
            action: action
        )
    }

    static func summaryValue(for state: DriveBackupSettings) -> String {
        if state.account == nil { return tr(.off) }
        if state.needsSignIn { return tr(.driveSignInAgain) }
        if state.needsDevice { return tr(.driveDeviceNotSet) }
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
                SettingsGroup(footer: tr(.driveBackupUnavailableFooter), topSpacing: 16) {
                    SettingsRow(symbol: "icloud.slash", title: tr(.driveBackupUnavailable))
                }
            } else {
                // ---- Last sync & live progress ----
                SettingsGroup(topSpacing: 16) {
                    SettingsRow(
                        symbol: state.lastSyncAt > 0 && state.lastError == nil ? "checkmark.icloud" : "icloud",
                        title: tr(.driveSyncLast),
                        subtitle: running ? nil : Self.statusSubtitle(result: drive.result, lastError: state.lastError)
                    ) {
                        Text(
                            state.lastSyncAt > 0
                                ? Self.formatTimestamp(state.lastSyncAt)
                                : tr(.driveBackupNever)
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
                        Text(tr(.driveSyncNow))
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .adaptiveGlassButton(prominent: true)
                    .disabled(!ready || running || drive.isAuthorizing)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                }

                // ---- Google account ----
                SettingsGroup(
                    header: tr(.driveAccountHeader),
                    footer: drive.connectError.map({ tr(.driveConnectFailed($0)) })
                ) {
                    accountRow(drive: drive, state: state, running: running)
                }

                // ---- This phone ----
                if connected {
                    SettingsGroup(
                        header: tr(.driveThisPhoneHeader),
                        footer: state.forkedTo.map({ tr(.driveForkedNotice($0)) })
                    ) {
                        if state.needsDevice {
                            SettingsRow(
                                symbol: "exclamationmark.triangle",
                                title: tr(.driveChooseDevice),
                                subtitle: tr(.driveChooseDeviceSubtitle),
                                enabled: !running
                            ) {
                                router.open(.driveDevices)
                            }
                        } else {
                            SettingsRow(
                                symbol: "iphone",
                                title: state.identity.deviceName,
                                subtitle: tr(.driveThisPhoneSubtitle),
                                value: tr(.driveRename),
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
                    header: tr(.driveAutoSyncHeader),
                    footer: tr(.driveAutoSyncFooter)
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
                        title: tr(.driveOverCellular),
                        subtitle: tr(.driveOverCellularSubtitle),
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
                        header: tr(.driveDevicesHeader),
                        footer: tr(.driveDevicesFooter)
                    ) {
                        devicesRows(drive: drive, state: state, running: running)
                    }
                }

                // ---- Restore ----
                SettingsGroup(
                    header: tr(.driveRestoreHeader),
                    footer: tr(.driveBackupFooter)
                ) {
                    SettingsRow(
                        symbol: "arrow.down.doc",
                        title: tr(.driveRestoreAsTitle),
                        subtitle: connected ? tr(.driveRestoreAsSubtitle) : tr(.driveRestoreConnectFirst),
                        enabled: connected && !state.needsSignIn && !running
                    ) {
                        router.open(.driveDevices)
                    }
                }
            }
        }
        .settingsGroupList()
        .navigationTitle(tr(.driveBackupTitle))
        .navigationBarTitleDisplayMode(.large)
        .task(id: state.account) {
            if state.account != nil && !state.needsSignIn {
                await drive.refreshDevices()
            }
        }
        .alert(tr(.driveDisconnectConfirmTitle), isPresented: $confirmDisconnect) {
            Button(tr(.disconnect), role: .destructive) { drive.disconnect() }
            Button(tr(.cancel), role: .cancel) {}
        } message: {
            Text(tr(.driveDisconnectConfirmBody))
        }
        .alert(
            deviceToRemove.map { tr(.driveRemoveConfirmTitle($0.name)) } ?? "",
            isPresented: Binding(
                get: { deviceToRemove != nil },
                set: { if !$0 { deviceToRemove = nil } }
            ),
            presenting: deviceToRemove
        ) { target in
            Button(tr(.delete), role: .destructive) {
                drive.remove(device: target)
                deviceToRemove = nil
            }
            Button(tr(.cancel), role: .cancel) { deviceToRemove = nil }
        } message: { target in
            let isMine = target.deviceId == state.identity.deviceId
            Text(isMine ? tr(.driveDeleteMineBody) : tr(.driveRemoveConfirmBody))
        }
        .alert(tr(.driveRenameTitle), isPresented: $renaming) {
            TextField(tr(.driveThisPhone), text: $renameDraft)
            Button(tr(.driveRename)) { drive.rename(renameDraft) }
            Button(tr(.cancel), role: .cancel) {}
        } message: {
            Text(tr(.driveRenameMessage))
        }
    }

    @ViewBuilder
    private func accountRow(drive: DriveBackupSession, state: DriveBackupSettings, running: Bool) -> some View {
        if let account = state.account {
            if state.needsSignIn {
                SettingsRow(
                    symbol: "exclamationmark.triangle",
                    title: account,
                    subtitle: tr(.driveSignInAgainSubtitle),
                    value: tr(.driveSignInAgain),
                    enabled: !drive.isAuthorizing
                ) {
                    Task { await drive.signIn() }
                }
            } else {
                SettingsRow(
                    symbol: "person.crop.circle",
                    title: state.accountName ?? account,
                    subtitle: state.accountName != nil ? account : nil,
                    value: tr(.disconnect),
                    enabled: !running
                ) {
                    confirmDisconnect = true
                }
            }
        } else {
            SettingsRow(
                symbol: "person.crop.circle",
                title: tr(.driveConnect),
                subtitle: tr(.driveConnectSubtitle),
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
            SettingsRow(symbol: "icloud", title: tr(.driveDevicesChecking)) {
                ProgressView()
            }
        case .failed(let message):
            SettingsRow(
                symbol: "exclamationmark.circle",
                title: tr(.driveDevicesFailed(message))
            ) {
                Task { await drive.refreshDevices() }
            }
        case .loaded(let list):
            if list.isEmpty {
                SettingsRow(symbol: "icloud", title: tr(.driveDevicesNone))
            } else {
                ForEach(list) { device in
                    let isMine = device.deviceId == state.identity.deviceId
                    SettingsRow(
                        symbol: "iphone",
                        title: device.name,
                        subtitle: Self.describe(device: device),
                        value: isMine ? tr(.driveThisPhone) : nil,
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
            return tr(.driveRestoreAsDone(device, SettingsBackup.countOfMonths(summary.months)))
        case .failed(let message, let restoring):
            return restoring ? tr(.driveRestoreFailed(message)) : tr(.driveSyncFailed(message))
        case .synced:
            return tr(.driveSyncDone)
        case nil:
            return lastError.map({ tr(.driveSyncFailed($0)) })
        }
    }

    static func describe(device: RemoteDevice) -> String {
        var parts: [String] = []
        if device.updatedAt > 0 {
            parts.append(tr(.driveDeviceSynced(formatTimestamp(device.updatedAt))))
        }
        parts.append(tr(.listeningMonthCount(device.months)))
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
            return (tr(.driveSyncPreparing), nil)
        case .uploading(let done, let total):
            let clampedTotal = max(total, 1)
            let current = min(max(done + 1, 1), clampedTotal)
            let base = tr(.driveSyncUploading(Int32(current), Int32(clampedTotal)))
            if total > 0 {
                let fraction = min(max(Double(done) / Double(total), 0), 1)
                return ("\(base) · \(LanguageBundle.percent(Int(fraction * 100)))", fraction)
            }
            return (base, nil)
        case .downloading(let device, let done, let total):
            let clampedTotal = max(total, 1)
            let current = min(max(done + 1, 1), clampedTotal)
            let base = tr(.driveSyncDownloading(device, Int32(current), Int32(clampedTotal)))
            if total > 0 {
                let fraction = min(max(Double(done) / Double(total), 0), 1)
                return ("\(base) · \(LanguageBundle.percent(Int(fraction * 100)))", fraction)
            }
            return (base, nil)
        case .restoring:
            return (tr(.driveBackupRestoring), nil)
        }
    }
}

extension BackupFrequency {
    var settingsLabel: String {
        switch self {
        case .off: return tr(.off)
        case .daily: return tr(.driveFrequencyDaily)
        case .weekly: return tr(.driveFrequencyWeekly)
        case .monthly: return tr(.driveFrequencyMonthly)
        }
    }
}
