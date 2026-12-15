import Foundation

extension L10n {
    static var driveBackupTitle: String {
        tr("drive_backup_title", fallback: "Google Drive backup")
    }

    static var driveBackupRowSubtitle: String {
        tr("drive_backup_row_subtitle", fallback: "Back up and sync Replay across your devices")
    }

    static var driveBackupUnavailable: String {
        tr("drive_backup_unavailable", fallback: "Google Drive backup isn't configured in this build.")
    }

    static var driveBackupUnavailableFooter: String {
        tr(
            "drive_backup_unavailable_footer",
            fallback:
                "Live Google Drive sign-in requires configured OAuth credentials. You can still export and import backups manually in Settings."
        )
    }

    static var driveBackupNever: String {
        tr("drive_backup_never", fallback: "Never")
    }

    static func driveRestoreFailed(_ message: String) -> String {
        String(
            format: tr("drive_restore_failed", fallback: "Restore failed: %1$@"),
            locale: LanguageBundle.locale, message)
    }

    static var driveAccountHeader: String {
        tr("drive_account_header", fallback: "Google account")
    }

    static func driveConnectFailed(_ message: String) -> String {
        String(
            format: tr("drive_connect_failed", fallback: "Couldn't connect: %1$@"),
            locale: LanguageBundle.locale, message)
    }

    static var driveConnect: String {
        tr("drive_connect", fallback: "Connect Google Drive")
    }

    static var driveConnectSubtitle: String {
        tr("drive_connect_subtitle", fallback: "Choose an account on this phone to back up to")
    }

    static var driveSignInAgainSubtitle: String {
        tr(
            "drive_sign_in_again_subtitle",
            fallback: "Google Drive access was removed. Sign in again to keep backing up.")
    }

    static var driveSignInAgain: String {
        tr("drive_sign_in_again", fallback: "Sign in")
    }

    static var driveRestoreHeader: String {
        tr("drive_restore_header", fallback: "Restore")
    }

    static var driveBackupFooter: String {
        tr(
            "drive_backup_footer",
            fallback:
                "Backups are kept in a hidden app folder in your Google Drive and count toward your Drive storage. Passwords and sign-ins are never included. To delete it, open Drive → Settings → Manage apps."
        )
    }

    static var driveRestoreConnectFirst: String {
        tr("drive_restore_connect_first", fallback: "Connect a Google account first")
    }

    static var driveRestoreAction: String {
        tr("drive_restore_action", fallback: "Restore")
    }

    static var driveDisconnectConfirmTitle: String {
        tr("drive_disconnect_confirm_title", fallback: "Disconnect Google Drive?")
    }

    static var driveDisconnectConfirmBody: String {
        tr(
            "drive_disconnect_confirm_body",
            fallback:
                "Syncing stops. Everything already in your Drive is kept, and your other devices' listening is removed from Replay on this phone until you connect again."
        )
    }

    static var driveBackupRestoring: String {
        tr("drive_backup_restoring", fallback: "Restoring…")
    }

    static var driveFrequencyDaily: String {
        tr("drive_frequency_daily", fallback: "Daily")
    }

    static var driveFrequencyWeekly: String {
        tr("drive_frequency_weekly", fallback: "Weekly")
    }

    static var driveFrequencyMonthly: String {
        tr("drive_frequency_monthly", fallback: "Monthly")
    }

    static var driveAutoSyncHeader: String {
        tr("drive_auto_sync_header", fallback: "Auto sync")
    }

    static var driveAutoSyncFooter: String {
        tr(
            "drive_auto_sync_footer",
            fallback:
                "This phone uploads its listening and downloads your other devices' in the background while the battery isn't low. A sync you start by hand counts toward the schedule."
        )
    }

    static var driveOverCellular: String {
        tr("drive_over_cellular", fallback: "Sync over mobile data")
    }

    static var driveOverCellularSubtitle: String {
        tr("drive_over_cellular_subtitle", fallback: "When off, automatic syncs wait for Wi-Fi")
    }

    static var driveChooseDevice: String {
        tr("drive_choose_device", fallback: "Choose this phone's device")
    }

    static var driveChooseDeviceSubtitle: String {
        tr("drive_choose_device_subtitle", fallback: "Back up as a new device, or restore as one already in Drive")
    }

    static var driveDeviceNotSet: String {
        tr("drive_device_not_set", fallback: "Choose device")
    }

    static func driveDeviceSynced(_ when: String) -> String {
        String(
            format: tr("drive_device_synced", fallback: "Synced %1$@"),
            locale: LanguageBundle.locale, when)
    }

    static var driveDevicesChecking: String {
        tr("drive_devices_checking", fallback: "Looking for devices…")
    }

    static func driveDevicesFailed(_ message: String) -> String {
        String(
            format: tr("drive_devices_failed", fallback: "Couldn't load devices: %1$@"),
            locale: LanguageBundle.locale, message)
    }

    static var driveDevicesFooter: String {
        tr(
            "drive_devices_footer",
            fallback: "Listening from every device adds up in Replay. Tap a device to delete its backup.")
    }

    static var driveDevicesHeader: String {
        tr("drive_devices_header", fallback: "Devices")
    }

    static var driveDevicesNone: String {
        tr("drive_devices_none", fallback: "No devices in this account yet")
    }

    static var driveDevicesNoneOther: String {
        tr("drive_devices_none_other", fallback: "No other devices in this account yet")
    }

    static var driveDevicesTitle: String {
        tr("drive_devices_title", fallback: "Back up or restore as")
    }

    static func driveForkedNotice(_ name: String) -> String {
        String(
            format: tr(
                "drive_forked_notice",
                fallback: "Another phone restored as this device, so this phone now syncs as %1$@."),
            locale: LanguageBundle.locale, name)
    }

    static var driveNewDevice: String {
        tr("drive_new_device", fallback: "Back up as a new device")
    }

    static var driveNewDeviceFooter: String {
        tr(
            "drive_new_device_footer",
            fallback:
                "Keeps this phone's listening as its own device. Your other devices' listening is added to Replay alongside it."
        )
    }

    static func driveRemoveConfirmTitle(_ name: String) -> String {
        String(
            format: tr("drive_remove_confirm_title", fallback: "Delete the backup of %1$@?"),
            locale: LanguageBundle.locale, name)
    }

    static var driveRemoveConfirmBody: String {
        tr(
            "drive_remove_confirm_body",
            fallback:
                "Its backup is deleted from Google Drive and its listening leaves Replay on all your devices. This can't be undone."
        )
    }

    static var driveDeleteMineBody: String {
        tr(
            "drive_delete_mine_body",
            fallback:
                "This phone's backup is deleted from Google Drive and auto sync is turned off. Replay on this phone keeps everything, and Sync now starts a new backup."
        )
    }

    static var driveRename: String {
        tr("drive_rename", fallback: "Rename")
    }

    static var driveRenameTitle: String {
        tr("drive_rename_title", fallback: "Rename this phone")
    }

    static var driveRenameMessage: String {
        tr("drive_rename_message", fallback: "Your other devices show this phone by this name.")
    }

    static func driveRestoreAsDone(_ device: String, _ months: String) -> String {
        String(
            format: tr("drive_restore_as_done", fallback: "Now syncing as %1$@ · %2$@"),
            locale: LanguageBundle.locale, device, months)
    }

    static var driveRestoreAsFooter: String {
        tr(
            "drive_restore_as_footer",
            fallback: "This phone becomes the device you pick: its listening history and settings replace this phone's."
        )
    }

    static var driveRestoreAsHeader: String {
        tr("drive_restore_as_header", fallback: "Restore as")
    }

    static var driveRestoreAsSubtitle: String {
        tr("drive_restore_as_subtitle", fallback: "Pick a device in your Drive to continue as")
    }

    static var driveRestoreAsTitle: String {
        tr("drive_restore_as_title", fallback: "Restore as another device")
    }

    static var driveSyncDone: String {
        tr("drive_sync_done", fallback: "Synced just now")
    }

    static func driveSyncDownloading(_ device: String, _ done: Int, _ total: Int) -> String {
        String(
            format: tr("drive_sync_downloading", fallback: "Downloading from %1$@ · %2$d of %3$d"),
            locale: LanguageBundle.locale, device, done, total)
    }

    static func driveSyncFailed(_ message: String) -> String {
        String(
            format: tr("drive_sync_failed", fallback: "Sync failed: %1$@"),
            locale: LanguageBundle.locale, message)
    }

    static var driveSyncLast: String {
        tr("drive_sync_last", fallback: "Last sync")
    }

    static var driveSyncNow: String {
        tr("drive_sync_now", fallback: "Sync now")
    }

    static var driveSyncPreparing: String {
        tr("drive_sync_preparing", fallback: "Preparing sync…")
    }

    static func driveSyncUploading(_ done: Int, _ total: Int) -> String {
        String(
            format: tr("drive_sync_uploading", fallback: "Uploading month %1$d of %2$d"),
            locale: LanguageBundle.locale, done, total)
    }

    static var driveThisPhone: String {
        tr("drive_this_phone", fallback: "This phone")
    }

    static var driveThisPhoneHeader: String {
        tr("drive_this_phone_header", fallback: "This phone")
    }

    static var driveThisPhoneSubtitle: String {
        tr("drive_this_phone_subtitle", fallback: "The device this phone backs up as")
    }

    static func driveRestoreConfirmTitle(_ name: String) -> String {
        String(
            format: tr("drive_restore_confirm_title", fallback: "Restore as %1$@?"),
            locale: LanguageBundle.locale, name)
    }

    static func driveRestoreConfirmBody(_ name: String) -> String {
        String(
            format: tr(
                "drive_restore_confirm_body",
                fallback:
                    "This phone becomes %1$@. Its listening history and settings replace this phone's, and from now on this phone syncs as %1$@. Sign-ins aren't included."
            ),
            locale: LanguageBundle.locale, name)
    }
}
