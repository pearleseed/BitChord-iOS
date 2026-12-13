import BitChordCore
import Downloads
import SwiftUI
import UIKit

#if os(iOS)
    import BackgroundTasks
#endif

// Ports MainActivity.kt's entry point and BitChordApplication.kt's process start.

@main
struct BitChordApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// UIKit callbacks SwiftUI has no modifier for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Finished background downloads wake the app here; the download queue takes them over. A wake
    /// that launched the process has no window and so no model yet, which ``SystemAppAccess`` builds.
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated {
            guard let model = SystemAppAccess.model() else {
                completionHandler()
                return
            }
            let done = UncheckedSendableBox(completionHandler)
            model.downloads.handleBackgroundEvents(identifier: identifier) { done.value() }
        }
    }
}

#if os(iOS)
    /// Registers and schedules opportunistic `BGAppRefreshTask` reconciliation for opted-in lists.
    enum SavedListRefreshScheduler {
        static let taskIdentifier = "com.music.bitchord.saved-list-sync"
        @MainActor private static var registered = false

        static var isPermittedInBundle: Bool {
            let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
            return ids?.contains(taskIdentifier) == true
        }

        @MainActor
        static func registerIfNeeded(scheduler: BGTaskScheduler = .shared) {
            guard !RootView.isUnitTestHost, !registered, isPermittedInBundle else { return }
            registered = true
            scheduler.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
                guard let refreshTask = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let finished = AtomicFlag(false)
                let jobBox = LockedValue<Task<Void, Never>?>(nil)
                refreshTask.expirationHandler = {
                    jobBox.value?.cancel()
                    if !finished.exchange(true) {
                        refreshTask.setTaskCompleted(success: false)
                    }
                }
                let job = Task { @MainActor in
                    guard let model = SystemAppAccess.model() else {
                        if !finished.exchange(true) { refreshTask.setTaskCompleted(success: false) }
                        return
                    }
                    await model.ensureListenerRestored()
                    scheduleIfNeeded(for: model, scheduler: scheduler)
                    let success: Bool
                    if model.accounts.isSignedIn,
                        model.settings.autoDownloadLikedSongs || model.settings.autoSyncSavedPlaylists
                    {
                        model.savedListSync.setProfileKey(model.accounts.listenerKey)
                        success = await model.savedListSync.reconcileBackground()
                    } else {
                        success = true
                    }
                    if !finished.exchange(true) {
                        refreshTask.setTaskCompleted(success: success)
                    }
                }
                jobBox.value = job
            }
        }

        @MainActor
        static func scheduleIfNeeded(for model: AppModel, scheduler: BGTaskScheduler = .shared) {
            guard !RootView.isUnitTestHost,
                model.launch.integratesWithSystem,
                !model.launch.isUITest,
                isPermittedInBundle
            else { return }
            guard model.accounts.isSignedIn,
                model.settings.autoDownloadLikedSongs || model.settings.autoSyncSavedPlaylists
            else {
                scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
                return
            }
            guard UIApplication.shared.backgroundRefreshStatus == .available else { return }
            let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
            request.earliestBeginDate = model.clock().addingTimeInterval(
                SavedListSyncCoordinator.minimumRefreshInterval)
            do {
                try scheduler.submit(request)
            } catch {
                DebugLog.d("Downloads", "could not schedule saved-list background refresh: \(error)")
            }
        }
    }
#endif

/// Carries a non-Sendable closure UIKit hands over across an isolation boundary it doesn't cross.
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
