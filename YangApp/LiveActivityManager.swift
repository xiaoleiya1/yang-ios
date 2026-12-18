import ActivityKit
import Foundation

/// Owns the YANG Live Activity （灵动岛 / 锁屏实时活动）.
///
/// Lifecycle follows the notification switch （通知接收， the
/// home bell / settings toggle, mirrored to UserDefaults by
/// HomeStore): notifications on means the activity runs and
/// shows 通知接收中 + the latest notification + server state,
/// so leaving the app leaves the island up; notifications off
/// ends it, so there is no island. One override: while First
/// is operating the Android the island shows the live action
/// instead (and runs even if notifications are off), then
/// falls back to the notification state when idle. There is no separate
/// 灵动岛 toggle and keep-alive no longer gates it — the
/// activity survives leaving the app by itself; keep-alive
/// only decides how fresh its updates are in the background.
/// Started and updated locally only — no push, so it works
/// without a paid developer account.
///
/// iOS caps a Live Activity at ~8 hours active; the stale date is
/// set accordingly and `apply()` (launch / become-active /
/// settings change) restarts a stale or ended one.
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private let queue = DispatchQueue(label: "yang.live-activity")
    // Last known pieces, merged across partial updates (server
    // state arrives every 20s, notifications whenever they land).
    private var latestTitle = ""
    private var latestBody = ""
    private var serverOnline = true
    private var agentBusy = false
    private var agentText = ""
    private var agentSince = 0.0
    /// Ongoing tasks by id (backup / upload / download /
    /// streaming / agent), merged by priority for the island.
    struct OngoingTask {
        var title: String
        var detail: String
        var progress: Double?
        var priority: Int
    }
    private var ongoing: [String: OngoingTask] = [:]
    private var topOngoing: OngoingTask? {
        ongoing.values.max { $0.priority < $1.priority }
    }
    // Fingerprint of the last state pushed, to skip no-op updates.
    // (Plain String: the ContentState type itself is iOS 16.1+.)
    private var lastSent: String?

    /// The notification switch, mirrored by HomeStore whenever
    /// the server confirms it. Defaults on, matching the
    /// server-side default before the first settings fetch.
    private var notificationsOn: Bool {
        UserDefaults.standard.register(
            defaults: ["yang-notifications-on": true])
        return UserDefaults.standard.bool(
            forKey: "yang-notifications-on")
    }

    /// The activity runs while notifications are on, and also
    /// while First is operating the Android (even with
    /// notifications off); idle + notifications off ends it.
    private var shouldRun: Bool {
        (notificationsOn && !PushManager.barkMode)
            || agentBusy || !ongoing.isEmpty
    }

    /// Reconcile with the notification switch: start/update
    /// while notifications are on, end when they are off.
    /// Safe to call from any thread. Starting needs the app
    /// in the foreground, so callers apply on launch, on
    /// becoming active, on toggle, and as the app resigns
    /// active — by the time the user has left, it is up.
    func apply() {
        queue.async { [weak self] in
            guard let self else { return }
            if #available(iOS 16.1, *) {
                if self.shouldRun {
                    self.startOrUpdate()
                } else {
                    self.endAll()
                }
            }
        }
    }

    /// New notification landed (PushManager poll / history fetch).
    func noteLatest(title: String, body: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.latestTitle = title
            self.latestBody = body
            if #available(iOS 16.1, *), self.shouldRun {
                self.startOrUpdate()
            }
        }
    }

    /// Server reachability from the capsule poll. Only pushes an
    /// update when something actually changed, so the 20s poll
    /// does not churn the activity.
    func noteServer(online: Bool) {
        queue.async { [weak self] in
            guard let self, self.serverOnline != online else { return }
            self.serverOnline = online
            if #available(iOS 16.1, *), self.shouldRun {
                self.startOrUpdate()
            }
        }
    }

    /// First started / changed / finished operating the
    /// Android (FirstStatusStore long-poll). Busy takes over
    /// the island with the live action; idle hands it back to
    /// the notification state, or ends it when notifications
    /// are off. Background freshness depends on keep-alive:
    /// with it on the poll keeps running and updates land
    /// live; without it iOS may suspend the app and the
    /// island keeps the last state until the next wake.
    func noteAgent(busy: Bool, text: String, since: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            let changed = self.agentBusy != busy
                || self.agentText != text
                || self.agentSince != since
            self.agentBusy = busy
            self.agentText = text
            self.agentSince = since
            guard changed, #available(iOS 16.1, *) else { return }
            if self.shouldRun {
                self.startOrUpdate()
            } else {
                self.endAll()
            }
        }
    }

    /// An ongoing task started / progressed / finished.
    /// `progress` nil = indeterminate. Ending the last task
    /// hands the island back to the notification state (or
    /// ends it when notifications are off).
    func noteOngoing(id: String, title: String, detail: String,
                     progress: Double?, priority: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ongoing[id] = OngoingTask(
                title: title, detail: detail,
                progress: progress.map { min(1, max(0, $0)) },
                priority: priority)
            if #available(iOS 16.1, *) { self.startOrUpdate() }
        }
    }

    func endOngoing(id: String) {
        queue.async { [weak self] in
            guard let self, self.ongoing.removeValue(forKey: id) != nil
            else { return }
            guard #available(iOS 16.1, *) else { return }
            if self.shouldRun {
                self.startOrUpdate()
            } else {
                self.endAll()
            }
        }
    }

    // MARK: - ActivityKit (queue-confined)

    @available(iOS 16.1, *)
    private var currentState: YangActivityAttributes.ContentState {
        YangActivityAttributes.ContentState(
            status: topOngoing?.title
                ?? (agentBusy ? "First 操作中" : "通知接收中"),
            latestTitle: latestTitle,
            latestBody: latestBody,
            serverOnline: serverOnline,
            agentBusy: agentBusy,
            agentText: agentText,
            agentSince: agentSince,
            ongoingTitle: topOngoing?.title,
            ongoingDetail: topOngoing?.detail,
            ongoingProgress: topOngoing?.progress,
            ongoingCount: ongoing.count)
    }

    @available(iOS 16.1, *)
    private func startOrUpdate() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }
        let state = currentState
        let fingerprint = [state.status, state.latestTitle,
                           state.latestBody,
                           state.serverOnline ? "1" : "0",
                           state.agentBusy == true ? "1" : "0",
                           state.agentText ?? "",
                           String(state.agentSince ?? 0),
                           state.ongoingTitle ?? "",
                           state.ongoingDetail ?? "",
                           String(state.ongoingProgress ?? -1),
                           String(state.ongoingCount ?? 0)]
            .joined(separator: "\u{1}")
        // Active, plus stale where it exists: `.stale` is iOS 16.2+
        // and referencing it here failed to compile against the
        // 16.0 deployment target despite an #available guard, so
        // spell it as "not ended/dismissed" — on 16.1 every
        // non-active state is one of those two, on 16.2+ the only
        // remainder is stale.
        let activities = Activity<YangActivityAttributes>.activities
            .filter { activity in
                activity.activityState == .active
                    || (activity.activityState != .ended
                        && activity.activityState != .dismissed)
            }
        // Keep exactly one; end duplicates from earlier launches.
        for extra in activities.dropFirst() {
            Task { await extra.end(dismissalPolicy: .immediate) }
        }
        if let activity = activities.first {
            guard fingerprint != lastSent
                    || activity.activityState != .active else { return }
            lastSent = fingerprint
            Task {
                if #available(iOS 16.2, *) {
                    await activity.update(ActivityContent(
                        state: state,
                        staleDate: Date().addingTimeInterval(8 * 3600)))
                } else {
                    await activity.update(using: state)
                }
            }
            return
        }
        lastSent = fingerprint
        do {
            if #available(iOS 16.2, *) {
                _ = try Activity.request(
                    attributes: YangActivityAttributes(),
                    content: ActivityContent(
                        state: state,
                        staleDate: Date().addingTimeInterval(8 * 3600)),
                    pushType: nil)
            } else {
                _ = try Activity.request(
                    attributes: YangActivityAttributes(),
                    contentState: state,
                    pushType: nil)
            }
        } catch {
            // Best-effort: user may have disabled Live Activities
            // for the app in system settings.
            lastSent = nil
        }
    }

    @available(iOS 16.1, *)
    private func endAll() {
        lastSent = nil
        for activity in Activity<YangActivityAttributes>.activities {
            Task { await activity.end(dismissalPolicy: .immediate) }
        }
    }
}
