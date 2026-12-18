import Foundation
import BackgroundTasks

/// Notifications are Bark-only (2026-12-18): no APNs
/// registration, no server-queue polling, no local
/// notifications, no silent-audio / location keep-alive.
/// Bark delivers to the lock screen and its tap opens a
/// yang:// deep link. HomeStore forces the server settings
/// `notifications_mode` to "bark" (see `syncBarkMode`).
///
/// What remains here is only the system-scheduled background
/// refresh that keeps the Honor local database current —
/// iOS decides when it runs, it is not a keep-alive.
final class PushManager {
    static let shared = PushManager()

    /// The one notification channel. Kept as a named constant
    /// so call sites read as intent, not a magic string.
    static let mode = "bark"

    func registerBackgroundRefresh() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.yang.workbench.refresh",
            using: nil
        ) { [weak self] task in
            guard let task = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handleBackgroundRefresh(task)
        }
        scheduleBackgroundRefresh()
    }

    func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(
            identifier: "com.yang.workbench.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleBackgroundRefresh()
        // setTaskCompleted must be called exactly once; the
        // expiration handler and the sync completion race.
        let lock = NSLock()
        var completed = false
        func complete(_ success: Bool) {
            lock.lock()
            let first = !completed
            completed = true
            lock.unlock()
            if first { task.setTaskCompleted(success: success) }
        }
        task.expirationHandler = { complete(false) }
        Task {
            await HonorBackgroundSync.run()
            complete(true)
        }
    }
}
