import UIKit
import CoreLocation
import Foundation
import WidgetKit
import UserNotifications

/// Data layer for the native home screen. Mirrors the web homepage:
/// capsule/server state from /api/capsule, card toggles and the bell
/// from /api/settings, records from /api/push/history, weather from
/// Open-Meteo, place name from BigDataCloud, native location with a
/// cache that only refreshes after 30 minutes and only re-renders
/// weather/place when the phone moved more than 500 m.
@MainActor
final class HomeStore: ObservableObject {
    static let base = URL(string: "https://113.44.75.227")!

    struct ServerState: Decodable {
        var online: Bool?
        var uptimeSeconds: Int?
        var cpuPercent: Double?
        var load1: Double?
        var memoryUsedPercent: Double?
        var diskUsedPercent: Double?

        enum CodingKeys: String, CodingKey {
            case online
            case uptimeSeconds = "uptime_seconds"
            case cpuPercent = "cpu_percent"
            case load1
            case memoryUsedPercent = "memory_used_percent"
            case diskUsedPercent = "disk_used_percent"
        }
    }

    struct NetworkState: Decodable {
        struct Interface: Decodable {
            var state: String?
            var rxBytes: Double?
            var txBytes: Double?

            enum CodingKeys: String, CodingKey {
                case state
                case rxBytes = "rx_bytes"
                case txBytes = "tx_bytes"
            }
        }
        var online: Bool?
        var interfaces: [String: Interface]?
        var rxBps: Double?
        var txBps: Double?
        enum CodingKeys: String, CodingKey {
            case online, interfaces
            case rxBps = "rx_bps"
            case txBps = "tx_bps"
        }
    }

    struct Reminder: Decodable, Identifiable {
        var kind: String?
        var text: String
        var priority: Int?
        var scene: String?
        var id: String { (kind ?? "") + text }
    }

    private struct CapsulePayload: Decodable {
        var server: ServerState?
        var network: NetworkState?
        var reminders: [Reminder]?
    }

    struct CustomTool: Decodable, Identifiable {
        var name: String
        var description: String?
        var path: String
        var id: String { path }
    }

    private struct SettingsPayload: Decodable {
        var cards: [String: Bool]?
        var notifications: Bool?
        var notificationsMode: String?
        var pushRules: [String: PushRule]?
        var iosOnline: Bool?
        var hiddenTools: [String]?
        var toolsOrder: [String]?
        var customTools: [CustomTool]?

        enum CodingKeys: String, CodingKey {
            case cards, notifications
            case notificationsMode = "notifications_mode"
            case pushRules = "push_rules"
            case iosOnline = "ios_online"
            case hiddenTools = "hidden_tools"
            case toolsOrder = "tools_order"
            case customTools = "custom_tools"
        }
    }

    struct PushRule: Decodable {
        var enabled: Bool?
        var channel: String?
    }

    struct NotifyItem: Decodable, Identifiable {
        var title: String?
        var body: String?
        var icon: String?
        var avatar: String?
        var at: Double?
        var long: Bool?
        var source: String?
        var url: String?
        var id: String { "\(at ?? 0)-\(title ?? "")-\(body ?? "")" }

        /// "微信 · 张三" + body -> app 微信, message 张三：body,
        /// matching the web notification card.
        var app: String {
            let parts = (title ?? "").split(separator: "·")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.first ?? title ?? "YANG"
        }
        var message: String {
            let parts = (title ?? "").split(separator: "·")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count > 1 {
                let head = parts.dropFirst().joined(separator: " · ")
                return (body?.isEmpty == false) ? "\(head)：\(body!)" : head
            }
            return body ?? ""
        }
        var imageURL: URL? {
            let raw = (avatar?.isEmpty == false) ? avatar! : (icon ?? "")
            guard !raw.isEmpty else { return nil }
            if let url = URL(string: raw), url.scheme != nil { return url }
            return URL(string: raw, relativeTo: HomeStore.base)
        }
        var date: Date { Date(timeIntervalSince1970: at ?? 0) }
    }

    private struct HistoryPayload: Decodable { var items: [NotifyItem]? }

    struct Weather {
        var temp: Double
        var code: Int
        var word: String {
            switch code {
            case 0: return "晴"
            case 1, 2: return "多云"
            case 3: return "阴"
            case 45, 48: return "雾"
            case 51...57: return "毛毛雨"
            case 61...67: return "雨"
            case 71...77: return "雪"
            case 80...82: return "阵雨"
            case 85, 86: return "阵雪"
            case 95...: return "雷雨"
            default: return ""
            }
        }
        var symbol: String {
            switch code {
            case 0: return "sun.max.fill"
            case 1, 2: return "cloud.sun.fill"
            case 3: return "cloud.fill"
            case 45, 48: return "cloud.fog.fill"
            case 51...57: return "cloud.drizzle.fill"
            case 71...77, 85, 86: return "cloud.snow.fill"
            case 95...: return "cloud.bolt.rain.fill"
            default: return "cloud.rain.fill"
            }
        }
    }

    @Published var server: ServerState?
    @Published var network: NetworkState?
    @Published var reminders: [Reminder] = []
    /// nil until the first capsule fetch lands, so launch
    /// does not flash 服务器离线 before anything is known.
    @Published var serverOnline: Bool?
    @Published var cards: [String: Bool] = [:]
    /// Server-side notification switch. Mirrored to
    /// UserDefaults on every confirmed change because the
    /// Live Activity （灵动岛） follows it and must read it
    /// synchronously outside this store (launch, resign
    /// active, background polls).
    @Published var notificationsOn: Bool = {
        UserDefaults.standard.register(
            defaults: ["yang-notifications-on": true])
        return UserDefaults.standard.bool(
            forKey: "yang-notifications-on")
    }() {
        didSet {
            guard notificationsOn != oldValue else { return }
            UserDefaults.standard.set(notificationsOn,
                                      forKey: "yang-notifications-on")
            LiveActivityManager.shared.apply()
        }
    }
    /// Notification delivery mode, server-stored: "auto" =
    /// online queue / offline Bark, "yang" = in-app queue +
    /// keep-alive polling, "bark" = Bark push (app keep-alive/
    /// polling fully off). Mirrored to
    /// UserDefaults so PushManager/KeepAlive/LiveActivity can
    /// gate synchronously at launch.
    @Published var notificationsMode: String = {
        UserDefaults.standard.register(
            defaults: ["yang-notify-mode": "auto"])
        return UserDefaults.standard.string(
            forKey: "yang-notify-mode") ?? "auto"
    }() {
        didSet {
            guard notificationsMode != oldValue else { return }
            UserDefaults.standard.set(notificationsMode,
                                      forKey: "yang-notify-mode")
            KeepAliveManager.shared.apply()
            if notificationsMode != "bark" {
                PushManager.shared.requestAuthorizationAndRegister()
                PushManager.shared.fetchPending()
            }
        }
    }
    @Published var pushRules: [String: PushRule] = [:]
    @Published var iosOnline = false
    @Published var hiddenTools: [String] = []
    @Published var toolsOrder: [String] = []
    @Published var customTools: [CustomTool] = []
    @Published var history: [NotifyItem] = []
    /// Last history fetch failed; empty + failed reads as
    /// 读取失败 instead of a misleading 暂无通知.
    @Published var historyFailed = false
    @Published var weather: Weather?
    @Published var place = ""
    @Published var coordinate: CLLocationCoordinate2D?
    @Published var androidPaired: Bool?
    @Published var transient: String?

    private var timers: [Timer] = []
    private var started = false
    private var transientTask: Task<Void, Never>?
    private var togglingNotifications = false
    private var locationDeniedHintShown = false
    private var lastToggleAt = Date.distantPast

    private var deviceToken: String? {
        let token = UserDefaults.standard.string(forKey: "yang-device-token")
        return (token?.isEmpty == false) ? token : nil
    }

    func cardEnabled(_ key: String) -> Bool { cards[key] != false }

    func start() {
        guard !started else { return }
        started = true
        refreshAll()
        startLocation()
        // Server state is cheap and the card should feel live;
        // history also refreshes instantly on new pushes below.
        timers.append(Timer.scheduledTimer(withTimeInterval: 5,
                                           repeats: true) { [weak self] _ in
            Task { @MainActor in self?.fetchCapsule() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60,
                                           repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.fetchHistory()
                self?.fetchSettings()
            }
        })
        NotificationCenter.default.addObserver(
            forName: .yangNewPush, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.fetchHistory() }
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 15,
                                           repeats: true) { [weak self] _ in
            Task { @MainActor in
                if UIApplication.shared.applicationState == .active {
                    self?.heartbeat()
                }
            }
        })
        heartbeat()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.heartbeat(background: true) }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
                self?.startLocation()
            }
        }
    }

    func refreshAll() {
        fetchCapsule()
        fetchSettings()
        fetchHistory()
        fetchDevices()
    }

    private var lastTransient = ""
    private var lastTransientAt = Date.distantPast
    func showTransient(_ text: String) {
        // Dedup repeats; failures stay up longer than
        // routine confirmations.
        let now = Date()
        if text == lastTransient,
           now.timeIntervalSince(lastTransientAt) < 4 { return }
        lastTransient = text
        lastTransientAt = now
        transient = text
        transientTask?.cancel()
        let failed = text.contains("失败")
            || text.contains("未开启")
            || text.contains("已关闭，去")
        transientTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: failed ? 3_600_000_000
                                    : 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.transient = nil
        }
    }

    // MARK: - Requests

    private func request(_ path: String, method: String = "GET",
                         authorized: Bool = false) -> URLRequest {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if authorized, let deviceToken {
            request.setValue("Bearer " + deviceToken,
                             forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func fetch<T: Decodable>(_ request: URLRequest,
                                     as type: T.Type) async -> T? {
        guard let (data, response) = try? await URLSession.shared.data(
                for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func fetchCapsule() {
        Task {
            let payload = await fetch(request("api/capsule"),
                                      as: CapsulePayload.self)
            serverOnline = payload != nil
            LiveActivityManager.shared.noteServer(
                online: payload != nil)
            guard let payload else { return }
            server = payload.server
            network = payload.network
            reminders = payload.reminders ?? []
        }
    }

    func fetchSettings() {
        Task {
            guard let payload = await fetch(request("api/settings"),
                                            as: SettingsPayload.self)
            else { return }
            cards = payload.cards ?? [:]
            // A settings fetch that started before a bell tap
            // must not flip the switch back when it lands.
            if Date().timeIntervalSince(lastToggleAt) > 10 {
                notificationsOn = payload.notifications != false
            }
            if let mode = payload.notificationsMode,
               ["auto", "yang", "bark"].contains(mode) {
                notificationsMode = mode
            }
            if let rules = payload.pushRules { pushRules = rules }
            iosOnline = payload.iosOnline == true
            hiddenTools = payload.hiddenTools ?? []
            toolsOrder = payload.toolsOrder ?? []
            customTools = payload.customTools ?? []
        }
    }

    func fetchHistory() {
        Task {
            guard let payload = await fetch(
                    request("api/push/history", authorized: true),
                    as: HistoryPayload.self) else {
                historyFailed = true
                YangAPI.diag("notify_history_load_failed")
                return
            }
            historyFailed = false
            history = payload.items ?? []
            if let latest = history.first {
                LiveActivityManager.shared.noteLatest(
                    title: latest.title ?? "YANG",
                    body: latest.body ?? "")
            }
        }
    }

    private func fetchDevices() {
        struct Payload: Decodable {
            var androidPaired: Bool?
            enum CodingKeys: String, CodingKey {
                case androidPaired = "android_paired"
            }
        }
        Task {
            guard let payload = await fetch(
                    request("api/devices/status", authorized: true),
                    as: Payload.self) else { return }
            androidPaired = payload.androidPaired
        }
    }

    func toggleNotifications() {
        // Turning on while the system permission is denied
        // used to flip the bell and then silently never
        // banner. Check first; prompt if never asked.
        guard !togglingNotifications else { return }
        if notificationsOn {
            performToggle()
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings {
            [weak self] settings in
            Task { @MainActor in
                guard let self else { return }
                switch settings.authorizationStatus {
                case .denied:
                    self.showTransient("系统通知已关闭，去设置开启")
                case .notDetermined:
                    let granted = (try? await UNUserNotificationCenter
                        .current().requestAuthorization(
                            options: [.alert, .sound, .badge,
                                      .timeSensitive])) == true
                    if granted {
                        PushManager.shared
                            .requestAuthorizationAndRegister()
                        self.performToggle()
                    } else {
                        self.showTransient("系统通知未开启")
                    }
                default:
                    self.performToggle()
                }
            }
        }
    }

    private func performToggle() {
        guard !togglingNotifications else { return }
        togglingNotifications = true
        Task {
            defer { togglingNotifications = false }
            struct Payload: Decodable {
                var ok: Bool?
                var notifications: Bool?
        var notificationsMode: String?
            }
            guard let payload = await fetch(
                    request("api/notifications/toggle", method: "POST",
                            authorized: true),
                    as: Payload.self), payload.ok == true else {
                showTransient("通知开关操作失败，检查网络后重试")
                YangAPI.diag("notify_switch_failed")
                return
            }
            lastToggleAt = Date()
            notificationsOn = payload.notifications != false
            showTransient(notificationsOn ? "通知已开启" : "通知已关闭")
            YangAPI.diag(notificationsOn ? "notify_on"
                                         : "notify_off")
        }
    }

    func setNotificationsMode(_ mode: String) {
        guard ["auto", "yang", "bark"].contains(mode),
              mode != notificationsMode else { return }
        let previous = notificationsMode
        notificationsMode = mode
        Task {
            struct Payload: Decodable {
                var ok: Bool?
                var notificationsMode: String?
                enum CodingKeys: String, CodingKey {
                    case ok
                    case notificationsMode = "notifications_mode"
                }
            }
            var request = request("api/notifications/mode",
                                  method: "POST", authorized: true)
            request.setValue("application/json",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: ["mode": mode])
            guard let payload = await fetch(request, as: Payload.self),
                  payload.ok == true else {
                notificationsMode = previous
                showTransient("通知方式切换失败，检查网络后重试")
                YangAPI.diag("notify_mode_failed")
                return
            }
            showTransient(mode == "bark" ? "通知走 Bark 接收"
                          : mode == "yang" ? "通知走 YANG 软件接收"
                          : "通知自动：在线软件，离线 Bark")
            YangAPI.diag("notify_mode_" + mode)
        }
    }

    /// Presence heartbeat for auto mode: foreground every 15s,
    /// background reports offline at once so the server switches
    /// to Bark without waiting for the 45s freshness window.
    func heartbeat(background: Bool = false) {
        Task {
            _ = try? await YangAPI.json(
                "/api/push/heartbeat", method: "POST",
                body: ["state": background ? "background"
                                           : "foreground"],
                authorized: true)
        }
    }

    func setPushRule(source: String, enabled: Bool,
                     channel: String) {
        pushRules[source] = PushRule(enabled: enabled,
                                     channel: channel)
        Task {
            let result = try? await YangAPI.json(
                "/api/notifications/rules", method: "POST",
                body: ["source": source, "enabled": enabled,
                       "channel": channel], authorized: true)
            if result?["ok"] as? Bool != true {
                showTransient("推送规则保存失败")
                fetchSettings()
            }
        }
    }

    func clearHistory() {
        Task {
            // Only clear locally once the server confirms;
            // clearing on failure made records vanish and
            // then resurrect on the next fetch.
            let ok: Bool
            if let (_, response) = try? await URLSession.shared.data(
                for: request("api/push/clear", method: "POST",
                             authorized: true)) {
                ok = (response as? HTTPURLResponse)?.statusCode == 200
            } else {
                ok = false
            }
            if ok {
                history = []
                historyFailed = false
                showTransient("通知记录已清空")
            } else {
                showTransient("清空失败，检查网络后重试")
                YangAPI.diag("notify_history_clear_failed")
            }
        }
    }

    // MARK: - Location, weather, sunset

    private struct LocationCache: Codable {
        var lat: Double
        var lng: Double
        var at: Double
        var place: String
        var temp: Double?
        var code: Int?
    }

    private let cacheKey = "yang-native-location-cache"

    private var locationCache: LocationCache? {
        get {
            guard let data = UserDefaults.standard.data(forKey: cacheKey)
            else { return nil }
            return try? JSONDecoder().decode(LocationCache.self, from: data)
        }
        set {
            if let newValue,
               let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: cacheKey)
                // Mirror for the weather/sunset widgets (no-op if
                // free signing stripped the app group).
                UserDefaults(suiteName: "group.com.yang.workbench")?
                    .set(data, forKey: cacheKey)
                reportLocation(newValue)
            }
        }
    }

    /// Server copy of the location cache for the widgets. Free
    /// signing strips the app group, so the mirror above may never
    /// reach the widget extension and the weather widget showed
    /// 无权限 while the app was authorized. Reporting here (owner
    /// token) and reading back with the widget's read-only key
    /// makes the app's permission cover the widgets. Deduped by
    /// content and throttled, so the 30-minute cache refresh does
    /// not spam the server or the widget reload budget.
    private var lastReportedLocation = ""
    private var lastLocationReportAt = Date.distantPast

    private func reportLocation(_ cache: LocationCache) {
        let signature = "\(cache.lat),\(cache.lng),\(cache.place),"
            + "\(cache.temp ?? 0),\(cache.code ?? -1)"
        guard signature != lastReportedLocation
                || Date().timeIntervalSince(lastLocationReportAt) > 6 * 3600
        else { return }
        lastReportedLocation = signature
        lastLocationReportAt = Date()
        var body: [String: Any] = ["lat": cache.lat, "lng": cache.lng,
                                   "place": cache.place]
        if let temp = cache.temp { body["temp"] = temp }
        if let code = cache.code { body["code"] = code }
        Task {
            let ok = (try? await YangAPI.json(
                "/api/location/report", method: "POST",
                body: body, authorized: true))?["ok"] as? Bool == true
            guard ok else {
                // Retry on the next cache write / app activation.
                lastReportedLocation = ""
                return
            }
            WidgetCenter.shared.reloadTimelines(
                ofKind: "YangWeatherWidget")
            WidgetCenter.shared.reloadTimelines(
                ofKind: "YangSunsetWidget")
        }
    }

    /// Show the cached fix immediately; re-request only when it is
    /// over 30 minutes old, and keep the displayed weather/place
    /// unless the phone actually moved (>500 m).
    func startLocation() {
        if let cache = locationCache {
            apply(cache)
            // Even a fresh cache goes to the server once per
            // launch (deduped in reportLocation), so the widgets
            // have coordinates after an upgrade, not only after
            // the next 30-minute refresh.
            reportLocation(cache)
            guard Date().timeIntervalSince1970 - cache.at > 30 * 60
            else { return }
            requestLocation { [weak self] coordinate in
                guard let self, let coordinate else { return }
                let old = CLLocation(latitude: cache.lat,
                                     longitude: cache.lng)
                let new = CLLocation(latitude: coordinate.latitude,
                                     longitude: coordinate.longitude)
                if new.distance(from: old) <= 500 {
                    var refreshed = cache
                    refreshed.at = Date().timeIntervalSince1970
                    self.locationCache = refreshed
                } else {
                    self.loadWeather(at: coordinate, announce: false)
                }
            }
            return
        }
        // Denied and no cache: weather/sunset cards simply
        // never appear. Say why once per launch instead of
        // leaving two cards silently missing.
        let status = CLLocationManager().authorizationStatus
        if status == .denied || status == .restricted {
            if !locationDeniedHintShown {
                locationDeniedHintShown = true
                showTransient("定位已关闭，天气和日落不可用")
            }
            return
        }
        // First-ever grant: immediate feedback and jump to
        // the weather card once it exists (pending-card
        // mechanism in HomeView), instead of leaving the
        // user staring at the greeting card wondering.
        let firstGrant = CLLocationManager().authorizationStatus
            == .notDetermined
        requestLocation { [weak self] coordinate in
            guard let self else { return }
            if let coordinate {
                self.loadWeather(at: coordinate,
                                 announce: firstGrant)
            } else if firstGrant {
                self.showTransient("定位未开启")
            }
        }
    }

    private func requestLocation(
        _ completion: @escaping (CLLocationCoordinate2D?) -> Void) {
        LocationManager.shared.onResult = { result in
            DispatchQueue.main.async {
                if let lat = result["lat"] as? Double,
                   let lng = result["lng"] as? Double {
                    completion(CLLocationCoordinate2D(latitude: lat,
                                                      longitude: lng))
                } else {
                    completion(nil)
                }
            }
        }
        LocationManager.shared.request()
    }

    private func apply(_ cache: LocationCache) {
        coordinate = CLLocationCoordinate2D(latitude: cache.lat,
                                            longitude: cache.lng)
        place = cache.place
        if let temp = cache.temp, let code = cache.code {
            weather = Weather(temp: temp, code: code)
        }
    }

    private func loadWeather(at coordinate: CLLocationCoordinate2D,
                             announce: Bool) {
        self.coordinate = coordinate
        Task {
            struct WeatherPayload: Decodable {
                struct Current: Decodable {
                    var temperature: Double
                    var code: Int
                    enum CodingKeys: String, CodingKey {
                        case temperature = "temperature_2m"
                        case code = "weather_code"
                    }
                }
                var current: Current?
            }
            struct PlacePayload: Decodable {
                var city: String?
                var locality: String?
                var principalSubdivision: String?
            }
            let weatherURL = URL(string:
                "https://api.open-meteo.com/v1/forecast?latitude=\(coordinate.latitude)&longitude=\(coordinate.longitude)&current=temperature_2m,weather_code&timezone=auto")!
            let placeURL = URL(string:
                "https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=\(coordinate.latitude)&longitude=\(coordinate.longitude)&localityLanguage=zh")!
            async let weatherPayload = fetch(URLRequest(url: weatherURL),
                                             as: WeatherPayload.self)
            async let placePayload = fetch(URLRequest(url: placeURL),
                                           as: PlacePayload.self)
            let (weatherResult, placeResult) =
                await (weatherPayload, placePayload)
            if let current = weatherResult?.current {
                weather = Weather(temp: current.temperature,
                                  code: current.code)
            }
            let name = placeResult?.city ?? placeResult?.locality
                ?? placeResult?.principalSubdivision ?? ""
            if !name.isEmpty { place = name }
            // Both lookups failed: do not stamp the old
            // city/weather onto the new coordinate for the
            // next 30 minutes (widgets included). The next
            // activation retries instead.
            guard weatherResult?.current != nil
                    || placeResult != nil else {
                if announce {
                    showTransient("定位开启成功")
                    NotificationCenter.default.post(
                        name: .yangHomeCard, object: "weather")
                }
                return
            }
            locationCache = LocationCache(
                lat: coordinate.latitude, lng: coordinate.longitude,
                at: Date().timeIntervalSince1970, place: place,
                temp: weather?.temp, code: weather?.code)
            if announce {
                showTransient(place.isEmpty
                              ? "定位开启成功"
                              : "定位开启成功 · \(place)")
                NotificationCenter.default.post(
                    name: .yangHomeCard, object: "weather")
            }
        }
    }

    /// Sunrise/sunset for today at the current coordinate
    /// (SunCalc, same math as the web homepage).
    var sunTimes: (sunrise: Date, sunset: Date)? {
        guard let coordinate else { return nil }
        let rad = Double.pi / 180
        let dayMs = 86400000.0
        let j1970 = 2440588.0
        let j2000 = 2451545.0
        let date = Date()
        let days = date.timeIntervalSince1970 * 1000 / dayMs
            - 0.5 + j1970 - j2000
        let lw = rad * -coordinate.longitude
        let phi = rad * coordinate.latitude
        let n = (days - 0.0009 - lw / (2 * .pi)).rounded()
        let ds = 0.0009 + lw / (2 * .pi) + n
        let m = rad * (357.5291 + 0.98560028 * ds)
        let l = m + rad * (1.9148 * sin(m) + 0.02 * sin(2 * m)
                           + 0.0003 * sin(3 * m)) + rad * 102.9372 + .pi
        let e = rad * 23.4397
        let dec = asin(sin(e) * sin(l))
        // Clamp: polar day/night pushes the argument past
        // [-1, 1] and acos(NaN) dates crash Int() downstream.
        let cosW = (sin(-0.833 * rad) - sin(phi) * sin(dec))
            / (cos(phi) * cos(dec))
        let w = acos(min(1, max(-1, cosW)))
        let a = 0.0009 + (w + lw) / (2 * .pi) + n
        let jNoon = j2000 + ds + 0.0053 * sin(m) - 0.0069 * sin(2 * l)
        let jSet = j2000 + a + 0.0053 * sin(m) - 0.0069 * sin(2 * l)
        let jRise = jNoon - (jSet - jNoon)
        func toDate(_ j: Double) -> Date {
            Date(timeIntervalSince1970: (j + 0.5 - j1970) * dayMs / 1000)
        }
        return (toDate(jRise), toDate(jSet))
    }
}

extension Notification.Name {
    /// Posted by PushManager when new queued notifications arrive,
    /// so the native home can refresh its notification card at once.
    static let yangNewPush = Notification.Name("yangNewPush")
}
