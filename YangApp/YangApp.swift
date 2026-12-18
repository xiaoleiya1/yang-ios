import SwiftUI
import UserNotifications
import WidgetKit

@main
struct YangApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        PushManager.shared.requestAuthorizationAndRegister()
        PushManager.shared.registerBackgroundRefresh()
        PushManager.shared.fetchPending()
        // 屏幕常亮 is persisted, but was only applied when the toggle
        // changed in settings, so it silently reset on every launch.
        UIApplication.shared.isIdleTimerDisabled =
            UserDefaults.standard.bool(forKey: "yang-keep-awake")
        KeepAliveManager.shared.apply()
        // First live status: one long-poll loop feeding the
        // remote-page capsule and the Dynamic Island. Runs
        // from launch so the island is already correct when
        // the user leaves the app mid-operation.
        Task { @MainActor in FirstStatusStore.shared.start() }
        // LAN browsing starts from the remote page, not here:
        // launch already prompts for notifications and (on the
        // home screen) location, and a third local-network
        // prompt before the user has seen the app teaches
        // nothing about why it is needed.
        return true
    }

    func applicationWillResignActive(_ application: UIApplication) {
        // Last foreground moment before leaving: make sure the
        // Live Activity is up (notifications on) or ended
        // (off). ActivityKit will not start one from the
        // background, so this cannot wait until exit.
        LiveActivityManager.shared.apply()
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Opening the app: pull anything queued, refresh the widget
        // once, and clear the badge the notifications accumulated.
        application.applicationIconBadgeNumber = 0
        // Permission may have just been granted in system
        // Settings; registering again is how the token lands.
        PushManager.shared.requestAuthorizationAndRegister()
        PushManager.shared.fetchPending()
        WidgetCenter.shared.reloadAllTimelines()
        KeepAliveManager.shared.apply()
        Task { @MainActor in FirstStatusStore.shared.start() }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler:
            @escaping (UIBackgroundFetchResult) -> Void
    ) {
        PushManager.shared.fetchPending { success in
            completionHandler(success ? .newData : .failed)
        }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushManager.shared.didRegister(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        print("APNs registration failed: \(error)")
    }

    // Show notifications while the app is in the foreground too.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // Server switch off means off, foreground included.
        UserDefaults.standard.register(
            defaults: ["yang-notifications-on": true])
        guard UserDefaults.standard.bool(
            forKey: "yang-notifications-on") else { return [] }
        return [.banner, .sound, .badge]
    }

    // Tapping a notification routes to the matching native screen.
    // On cold launch ContentView may not exist yet, so the URL is
    // parked in PendingDeepLink and consumed when it appears.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let urlString = response.notification.request.content
            .userInfo["url"] as? String
        let url = urlString.flatMap(URL.init(string:))
            ?? URL(string: "https://113.44.75.227/#notifications")!
        await MainActor.run { PendingDeepLink.open(url) }
    }
}

extension Notification.Name {
    /// Deep link to route onto a native screen (notification tap).
    static let yangOpenURL = Notification.Name("yangOpenURL")
    /// Widget tap asking home to show a card (weather/sunset/server).
    static let yangHomeCard = Notification.Name("yangHomeCard")
}

/// Deep link waiting for ContentView (notification/widget tap on
/// cold launch arrives before the shell exists).
enum PendingDeepLink {
    static var url: URL?

    static func open(_ url: URL) {
        self.url = url
        NotificationCenter.default.post(name: .yangOpenURL, object: url)
    }

    static func consume() -> URL? {
        defer { url = nil }
        return url
    }
}
