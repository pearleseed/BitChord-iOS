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
                SettingsGroup(footer: tr(.driveNewDeviceFooter), topSpacing: 16) {
                    SettingsRow(
                        symbol: "icloud.and.arrow.up",
                        title: tr(.driveNewDevice),
                        subtitle: drive.defaultDeviceName()
                    ) {
                        drive.chooseNewDevice()
                        dismiss()
                    }
                }
            }

            SettingsGroup(
                header: tr(.driveRestoreAsHeader),
                footer: tr(.driveRestoreAsFooter),
                topSpacing: state.needsDevice ? 26 : 16
            ) {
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
                    let others = list.filter { $0.deviceId != state.identity.deviceId }
                    if others.isEmpty {
                        SettingsRow(symbol: "icloud", title: tr(.driveDevicesNoneOther))
                    } else {
                        ForEach(others) { device in
                            SettingsRow(
                                symbol: "iphone",
                                title: device.name,
                                subtitle: DriveBackupScreen.describe(device: device),
                                value: tr(.driveRestoreAction)
                            ) {
                                deviceToRestore = device
                            }
                        }
                    }
                }
            }
        }
        .settingsGroupList()
        .navigationTitle(tr(.driveDevicesTitle))
        .navigationBarTitleDisplayMode(.large)
        .task {
            await drive.refreshDevices()
        }
        .alert(
            deviceToRestore.map { tr(.driveRestoreConfirmTitle($0.name)) } ?? "",
            isPresented: Binding(
                get: { deviceToRestore != nil },
                set: { if !$0 { deviceToRestore = nil } }
            ),
            presenting: deviceToRestore
        ) { target in
            Button(tr(.driveRestoreAction), role: .destructive) {
                drive.restore(as: target, confirmed: true)
                deviceToRestore = nil
                dismiss()
            }
            Button(tr(.cancel), role: .cancel) {
                deviceToRestore = nil
            }
        } message: { target in
            Text(tr(.driveRestoreConfirmBody(target.name)))
        }
    }
}
