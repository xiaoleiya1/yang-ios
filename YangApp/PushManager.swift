import Foundation
import UIKit
import WidgetKit
import BackgroundTasks
import UserNotifications

/// APNs push: asks permission, registers, and sends the device token to
/// the workbench server so Sunny/tools can push to this iPhone.
/// Sending requires an APNs key (.p8) from the Apple Developer account;
/// the server side is ready at POST /api/push/register.
final class PushManager {
    static let shared = PushManager()
    private let serverBase = URL(string: "https://113.44.75.227")!
    // Completions waiting on the in-flight fetchPending request.
    // fetchPending is called from launch, the 5s poll timer,
    // location updates, background refresh and APNs delivery, often
    // overlapping; without coalescing, two concurrent calls read the
    // same `since` and post duplicate local notifications.
    private var pendingCompletions: [(Bool) -> Void]?
    private let pendingLock = NSLock()

    /// Bark mode: no in-app push registration or queue polling
    /// at all — Bark delivers, tap opens a yang:// deep link.
    static var barkMode: Bool {
        UserDefaults.standard.register(
            defaults: ["yang-notify-mode": "auto"])
        return UserDefaults.standard.string(
            forKey: "yang-notify-mode") == "bark"
    }

    func requestAuthorizationAndRegister() {
        guard !Self.barkMode else { return }
        // Register unconditionally: a denied alert permission
        // still allows silent/background delivery, and the
        // token must reach the server either way. Only the
        // prompt itself is gated on notDetermined, so calling
        // this on every become-active never re-prompts.
        DispatchQueue.main.async {
            UIApplication.shared.registerForRemoteNotifications()
        }
        UNUserNotificationCenter.current().getNotificationSettings {
            settings in
            guard settings.authorizationStatus == .notDetermined
            else { return }
            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge, .timeSensitive]
            ) { _, _ in }
        }
    }

    func didRegister(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: "apns_token")
        var request = URLRequest(url: serverBase.appendingPathComponent("api/push/register"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "token": token,
            "platform": "ios",
            "device": UIDevice.current.name,
        ])
        URLSession.shared.dataTask(with: request).resume()
    }

    // Keep-alive: background refresh polls the server queue and turns
    // queued messages into local notifications. Real APNs alerts are
    // delivered by iOS itself even when the app is killed.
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
        // expiration handler and the fetch completion race.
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
        // Also keep the Honor local database current in the
        // background (version check; snapshot only on change).
        let group = DispatchGroup()
        group.enter()
        Task { await HonorBackgroundSync.run(); group.leave() }
        group.enter()
        var fetchOK = false
        fetchPending { success in fetchOK = success; group.leave() }
        group.notify(queue: .global()) { complete(fetchOK) }
    }

    func fetchPending(completion: ((Bool) -> Void)? = nil) {
        if Self.barkMode { completion?(true); return }
        pendingLock.lock()
        if pendingCompletions != nil {
            if let completion { pendingCompletions?.append(completion) }
            pendingLock.unlock()
            return
        }
        pendingCompletions = completion.map { [$0] } ?? []
        pendingLock.unlock()

        func finish(_ success: Bool) {
            pendingLock.lock()
            let completions = pendingCompletions ?? []
            pendingCompletions = nil
            pendingLock.unlock()
            completions.forEach { $0(success) }
        }

        let since = UserDefaults.standard.integer(forKey: "yang-push-since")
        guard let url = URL(string:
            "https://113.44.75.227/api/push/pending?since=\(since)")
        else { finish(false); return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = UserDefaults.standard.string(forKey: "yang-device-token"),
           !token.isEmpty {
            // Share with the widget. Do NOT reload timelines here:
            // fetchPending runs every 5s, and unconditional reloads
            // burn the widget's daily refresh budget so real new
            // messages stop updating it. Reload only on new items
            // (below) and when the app becomes active.
            UserDefaults(suiteName: "group.com.yang.workbench")?
                .set(token, forKey: "yang-device-token")
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let data, error == nil,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any] else {
                finish(false)
                return
            }
            if let now = object["now"] as? Int {
                UserDefaults.standard.set(now, forKey: "yang-push-since")
            }
            let items = object["items"] as? [[String: Any]] ?? []
            if let latest = items.last {
                LiveActivityManager.shared.noteLatest(
                    title: latest["title"] as? String ?? "YANG",
                    body: latest["body"] as? String ?? "")
            }
            if !items.isEmpty {
                // New message: wake the widget and the native home
                // notification card immediately.
                DispatchQueue.main.async {
                    WidgetCenter.shared.reloadAllTimelines()
                    NotificationCenter.default.post(
                        name: .yangNewPush, object: nil)
                }
            }
            // Server switch off: history/widget/island still
            // update above, but nothing banners or sounds.
            UserDefaults.standard.register(
                defaults: ["yang-notifications-on": true])
            guard UserDefaults.standard.bool(
                forKey: "yang-notifications-on") else {
                finish(true)
                return
            }
            for item in items {
                // Sender avatar wins over the app icon, matching the
                // homepage notification card. Both may be "".
                let avatar = item["avatar"] as? String ?? ""
                let icon = item["icon"] as? String ?? ""
                self?.localNotify(
                    title: item["title"] as? String ?? "YANG",
                    body: item["body"] as? String ?? "",
                    icon: avatar.isEmpty ? icon : avatar,
                    long: item["long"] as? Bool == true,
                    url: item["url"] as? String
                        ?? "https://113.44.75.227/#notifications")
            }
            finish(true)
        }.resume()
    }

    /// Local notification from the polled server queue.
    func localNotify(title: String, body: String, icon: String = "",
                     long: Bool = false, url: String = "") {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.badge = 1
        if !url.isEmpty { content.userInfo = ["url": url] }
        if long { content.interruptionLevel = .timeSensitive }
        func post() {
            // Long repeats are scheduled here, after the icon
            // attachment is set, so repeats carry the avatar too
            // (previously they were copied before it existed).
            if long {
                for delay in [8.0, 20.0] {
                    let repeatContent = content.mutableCopy()
                        as! UNMutableNotificationContent
                    UNUserNotificationCenter.current().add(
                        UNNotificationRequest(
                            identifier: UUID().uuidString,
                            content: repeatContent,
                            trigger: UNTimeIntervalNotificationTrigger(
                                timeInterval: delay, repeats: false)))
                }
            }
            let request = UNNotificationRequest(
                identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
        // Icons may arrive as server-relative paths
        // (/api/icons/…); resolve like the home card does.
        guard !icon.isEmpty,
              let iconURL = URL(string: icon, relativeTo: serverBase)?
                .absoluteURL,
              iconURL.scheme == "https" || iconURL.scheme == "http"
        else {
            post()
            return
        }
        var iconRequest = URLRequest(url: iconURL)
        // A slow icon must not hold the notification hostage:
        // the queue cursor already advanced past this item.
        iconRequest.timeoutInterval = 4
        URLSession.shared.downloadTask(with: iconRequest) {
            location, response, _ in
            if let location,
               (response as? HTTPURLResponse)?.statusCode == 200 {
                // Keep the real extension: an attachment whose file
                // extension lies about its type is rejected by iOS.
                let ext = iconURL.pathExtension.lowercased()
                let target = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        UUID().uuidString + "." +
                        (["png", "jpg", "jpeg", "gif"].contains(ext)
                            ? ext : "png"))
                try? FileManager.default.moveItem(at: location, to: target)
                if let attachment = try? UNNotificationAttachment(
                    identifier: "icon", url: target) {
                    content.attachments = [attachment]
                }
            }
            post()
        }.resume()
    }
}
