import BitChordCore
import Replay
import SwiftUI

// Ports ui/screens/DriveDevicesScreen.kt: choose this device's identity (new device or restore as
// an existing device in Drive).

struct DriveDevicesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var deviceToRestore: RemoteDevice?

    var body: some View {
        let drive = app.driveBackup
        let state = drive.settings

        List {
            if state.needsDevice {
                SettingsGroup(footer: L10n.driveNewDeviceFooter, topSpacing: 16) {
                    SettingsRow(
                        symbol: "icloud.and.arrow.up",
                        title: L10n.driveNewDevice,
                        subtitle: drive.defaultDeviceName()
                    ) {
                        drive.chooseNewDevice()
                        dismiss()
                    }
                }
            }

            SettingsGroup(
                header: L10n.driveRestoreAsHeader,
                footer: L10n.driveRestoreAsFooter,
                topSpacing: state.needsDevice ? 26 : 16
            ) {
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
                    let others = list.filter { $0.deviceId != state.identity.deviceId }
                    if others.isEmpty {
                        SettingsRow(symbol: "icloud", title: L10n.driveDevicesNoneOther)
                    } else {
                        ForEach(others) { device in
                            SettingsRow(
                                symbol: "iphone",
                                title: device.name,
                                subtitle: DriveBackupScreen.describe(device: device),
                                value: L10n.driveRestoreAction
                            ) {
                                deviceToRestore = device
                            }
                        }
                    }
                }
            }
        }
        .settingsGroupList()
        .navigationTitle(L10n.driveDevicesTitle)
        .navigationBarTitleDisplayMode(.large)
        .task {
            await drive.refreshDevices()
        }
        .alert(
            deviceToRestore.map { L10n.driveRestoreConfirmTitle($0.name) } ?? "",
            isPresented: Binding(
                get: { deviceToRestore != nil },
                set: { if !$0 { deviceToRestore = nil } }
            ),
            presenting: deviceToRestore
        ) { target in
            Button(L10n.driveRestoreAction, role: .destructive) {
                drive.restore(as: target, confirmed: true)
                deviceToRestore = nil
                dismiss()
            }
            Button(L10n.cancel, role: .cancel) {
                deviceToRestore = nil
            }
        } message: { target in
            Text(L10n.driveRestoreConfirmBody(target.name))
        }
    }
}
