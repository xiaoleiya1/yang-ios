import SwiftUI
import Photos
import CoreLocation
import UserNotifications
import UIKit

/// Settings = this iPhone only: notification channel and
/// display switches, the admin entry, permission status and
/// version. Management lives in 后台， downloads on the web
/// download page — neither is duplicated here. Entering the
/// page checks for an update by itself; a red dot after the
/// version number is the only signal, and tapping the version
/// row downloads it.
struct SettingsView: View {
    @ObservedObject var store: HomeStore
    var onOpenAdmin: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(YangGlassCards.storageKey)
    private var liquidGlassCards = true
    @AppStorage("yang-immersive") private var immersive = false
    @AppStorage("yang-keep-awake") private var keepAwake = false
    @AppStorage("yang-haptics") private var haptics = true
    @State private var updateStatus = ""
    /// Set by the automatic check on entry when the server has
    /// a newer build; drives the red dot and the row tap.
    @State private var availableUpdate: (version: String, url: URL)?
    @State private var downloadingUpdate = false
    @State private var shareItem: ShareItem?
    @State private var notificationStatus = "…"
    /// Bumped on become-active so permission rows re-read
    /// after a trip to system Settings (onAppear does not
    /// fire again when the sheet was already up).
    @State private var permissionTick = 0
    /// Feedback that must be visible inside the sheet; the
    /// home capsule transient is hidden behind it.
    @State private var permissionHint = ""
    @State private var diagStatus = ""
    @State private var uploadingDiag = false
    @State private var healthStatus = ""
    @State private var checkingHealth = false
    /// yang://keyboard / yang://voice 深链直达键盘引导页。
    @State private var showKeyboardGuide = false

    /// Server-side switch (same one as the home bell): the toggle
    /// only moves when the server confirms, via `notificationsOn`.
    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: { store.notificationsOn },
            set: { value in
                if value != store.notificationsOn {
                    store.toggleNotifications()
                }
            })
    }

    private var locationStatus: String {
        _ = permissionTick
        let manager = CLLocationManager()
        let base: String
        switch manager.authorizationStatus {
        case .authorizedAlways: base = "始终允许"
        case .authorizedWhenInUse: base = "使用时允许"
        case .denied, .restricted: return "已拒绝"
        default: return "未设置"
        }
        return manager.accuracyAuthorization == .reducedAccuracy
            ? base + " · 大致位置" : base
    }

    private func refreshNotificationStatus() {
        UNUserNotificationCenter.current()
            .getNotificationSettings { settings in
                let text: String
                switch settings.authorizationStatus {
                case .authorized, .ephemeral: text = "已允许"
                case .provisional: text = "静默允许"
                case .denied: text = "已拒绝"
                default: text = "未设置"
                }
                DispatchQueue.main.async { notificationStatus = text }
            }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                YangBackground()
                ScrollView {
                    LazyVStack(spacing: YangLayout.sectionGap) {
                        adminEntry
                        localCard
                        aboutCard
                    }
                    .padding(.horizontal, YangLayout.margin)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
            .foregroundStyle(YangTheme.text)
            .tint(YangTheme.accent)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .yangGlassButton(prominent: true)
                }
            }
        }
        .onAppear {
            refreshNotificationStatus()
            checkForUpdate()
            if UserDefaults.standard.bool(
                forKey: "yang-open-keyboard-guide") {
                UserDefaults.standard.set(
                    false, forKey: "yang-open-keyboard-guide")
                showKeyboardGuide = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification)) { _ in
            permissionTick += 1
            refreshNotificationStatus()
        }
        .onChange(of: store.transient) { transient in
            // Bell-toggle failures land on the home capsule,
            // which this sheet covers; mirror them here.
            if let transient,
               transient.contains("失败")
                || transient.contains("系统通知") {
                permissionHint = transient
            }
        }
        .presentationDetents([.large])
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
                .yangThemeScheme()
        }
    }

    // MARK: - Cards

    private var adminEntry: some View {
        VStack(spacing: 0) {
            SettingsActionRow("后台", symbol: "slider.horizontal.3") {
                onOpenAdmin()
            }
            SettingsRowDivider()
            NavigationLink {
                StorageView()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "externaldrive.fill")
                    Text("备份存储")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            YangTheme.secondary.opacity(0.7))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            SettingsRowDivider()
            NavigationLink {
                KeyboardGuideView()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "keyboard.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("YANG 键盘")
                        Text("九宫格/26键 · 长按空格语音 · 定制工具栏")
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            YangTheme.secondary.opacity(0.7))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .yangGroupedCard()
        .navigationDestination(isPresented: $showKeyboardGuide) {
            KeyboardGuideView()
        }
    }

    /// One 本机 card: notification channel + display
    /// switches. Bark (default) is lock-screen push with
    /// no keep-alive; YANG is the in-app list. No
    /// keep-alive toggles either way (2026-12-18).
    private var localCard: some View {
        // Slim (5.0): 通知接收 / 液态玻璃 / 触感反馈 toggles
        // and the permission list are gone — glass and
        // haptics are always on, permissions are requested
        // at the moment of use. 沉浸模式 stays.
        SettingsSection("本机") {
            notificationModeRow
            SettingsRowDivider()
            SettingsToggleRow("沉浸模式",
                              symbol: "rectangle.inset.filled",
                              isOn: $immersive)
            SettingsRowDivider()
            SettingsToggleRow("屏幕常亮", symbol: "sun.max.fill",
                              isOn: $keepAwake)
                .onChange(of: keepAwake) { value in
                    UIApplication.shared.isIdleTimerDisabled = value
                }
        }
    }

    /// Tappable Bark / YANG segmented choice. The old row
    /// was static text with a chevron, so it looked
    /// tappable but did nothing.
    private var notificationModeRow: some View {
        HStack(spacing: 12) {
            SettingsRowIcon(symbol: "bell.badge.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text("通知方式")
                Text(store.notificationsMode == "yang"
                     ? "软件内接收 · 不保活"
                     : "锁屏推送 · 不耗电")
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
            }
            Spacer(minLength: 8)
            Picker("通知方式", selection: Binding(
                get: { store.notificationsMode },
                set: { store.setNotificationsMode($0) })) {
                Text("Bark").tag("bark")
                Text("YANG").tag("yang")
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
            .accessibilityLabel("通知方式")
        }
        .padding(.vertical, 10)
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private var permissionCard: some View {
        SettingsSection("权限") {
            // Each row goes to system Settings: the status
            // text alone was a dead end when it said 已拒绝.
            Button { openSystemSettings() } label: {
                SettingsValueRow("定位", symbol: "location.fill",
                                 value: locationStatus)
            }
            .buttonStyle(.plain)
            SettingsRowDivider()
            Button { openSystemSettings() } label: {
                SettingsValueRow("通知", symbol: "bell.fill",
                                 value: notificationStatus)
            }
            .buttonStyle(.plain)
            SettingsRowDivider()
            Button { openSystemSettings() } label: {
                SettingsValueRow("相册", symbol: "photo.on.rectangle",
                                 value: photoStatus)
            }
            .buttonStyle(.plain)
            SettingsRowDivider()
            SettingsActionRow("去系统设置修改", symbol: "gearshape") {
                openSystemSettings()
            }
        }
    }

    private var photoStatus: String {
        _ = permissionTick
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return "已允许"
        case .limited: return "部分允许"
        case .denied, .restricted: return "已拒绝"
        default: return "未设置"
        }
    }

    private var aboutCard: some View {
        SettingsSection("关于") {
            Button {
                startUpdate()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "info.circle.fill")
                    Text("版本")
                    Spacer()
                    Text(versionText)
                        .foregroundStyle(YangTheme.secondary)
                    if availableUpdate != nil {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(availableUpdate == nil
                ? "版本 \(versionText)"
                : "版本 \(versionText)，有新版本，点按更新")
            if !updateStatus.isEmpty {
                Text(updateStatus)
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
            }
            Button {
                runHealthCheck()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "heart.text.square.fill")
                    Text("一键体检")
                    Spacer()
                    if checkingHealth {
                        ProgressView()
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(checkingHealth)
            if !healthStatus.isEmpty {
                Text(healthStatus)
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
            }
            SettingsRowDivider()
            Button {
                uploadDiagnostics()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "stethoscope")
                    Text("上传诊断")
                    Spacer()
                    if uploadingDiag {
                        ProgressView()
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(uploadingDiag)
            if !diagStatus.isEmpty {
                Text(diagStatus)
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
            }
        }
    }

    /// One-tap health check: server, update channel,
    /// pairing, Android channel, storage, permissions —
    /// each line a plain verdict with its latency.
    private func runHealthCheck() {
        checkingHealth = true
        healthStatus = "正在体检…"
        Task {
            var lines: [String] = []
            func probe(_ name: String, _ path: String,
                       authorized: Bool = false) async {
                let start = Date()
                do {
                    _ = try await YangAPI.json(
                        path, authorized: authorized)
                    let ms = Int(Date()
                        .timeIntervalSince(start) * 1000)
                    lines.append("✓ \(name) · \(ms)ms")
                } catch {
                    lines.append("✗ \(name) · "
                        + YangAPI.friendly(error))
                }
            }
            await probe("服务器", "/api/health")
            await probe("更新通道", "/api/update/ios")
            await probe("通知记录", "/api/push/history",
                        authorized: true)
            await probe("备份存储", "/api/storage/status",
                        authorized: true)
            await probe("安卓通道", "/api/agent/status?limit=1",
                        authorized: true)
            lines.append("通道 · "
                + LANManager.shared.androidChannelText)
            lines.append("定位 · " + locationStatus
                         + " · 通知 · " + notificationStatus
                         + " · 相册 · " + photoStatus)
            let free = (try? FileManager.default
                .attributesOfFileSystem(
                    forPath: NSHomeDirectory())[.systemFreeSize]
                as? NSNumber)?.int64Value ?? 0
            lines.append("本机可用空间 · "
                + ByteCountFormatter.string(
                    fromByteCount: free,
                    countStyle: .file))
            healthStatus = lines.joined(separator: "\n")
            checkingHealth = false
            YangAPI.diag("health_check_done",
                         lines.joined(separator: "; "))
        }
    }

    /// Manual diagnostics upload: the whole local event log
    /// (no sensitive content) goes to the server so First can
    /// locate on-device failures from evidence.
    private func uploadDiagnostics() {
        uploadingDiag = true
        diagStatus = "正在上传诊断…"
        Task {
            do {
                let count = try await DiagLog.upload()
                diagStatus = count == 0
                    ? "暂无诊断记录"
                    : "诊断已上传（\(count) 条），"
                        + "告诉 First 即可排查"
            } catch {
                diagStatus = "诊断上传失败："
                    + YangAPI.friendly(error)
            }
            uploadingDiag = false
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"]
            as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    /// Automatic check when the settings page opens. Silent
    /// when already current or unreachable — the red dot is
    /// the only outcome, no button and no status text.
    /// completion: true = newer build available,
    /// false = already current, nil = check failed. The
    /// on-appear call passes none and stays silent.
    private func checkForUpdate(
        completion: ((Bool?) -> Void)? = nil) {
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "0"
        guard let endpoint = URL(
            string: "https://113.44.75.227/api/update/ios") else {
            completion?(nil)
            return
        }
        var request = URLRequest(url: endpoint)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard let data,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let info = try? JSONSerialization.jsonObject(with: data)
                      as? [String: Any],
                  let version = info["version"] as? String,
                  let urlText = info["url"] as? String,
                  let url = URL(string: urlText) else {
                DiagLog.record("settings_update_check_failed")
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            let newer = version.compare(current, options: .numeric)
                == .orderedDescending
            DispatchQueue.main.async {
                // Clear a stale red dot too (already updated
                // via the download page since last check).
                availableUpdate = newer
                    ? (version: version, url: url) : nil
                completion?(newer)
            }
        }.resume()
    }

    /// Tapping the version row (red dot showing) downloads the
    /// new IPA and hands it to the system share sheet so the
    /// user can pick their signing app.
    private func startUpdate() {
        guard !downloadingUpdate else { return }
        guard let update = availableUpdate else {
            // No red dot: a tap re-checks and says so, instead
            // of doing nothing whether current or unreachable.
            updateStatus = "正在检查更新…"
            checkForUpdate { newer in
                switch newer {
                case .some(true):
                    updateStatus = "发现新版本，点按版本号下载"
                case .some(false):
                    updateStatus = "已是最新版本"
                case .none:
                    updateStatus = "检查失败，点按版本号重试"
                }
            }
            return
        }
        downloadingUpdate = true
        updateStatus = "发现新版本 \(update.version)，正在下载…"
        var downloadRequest = URLRequest(url: update.url)
        downloadRequest.cachePolicy =
            .reloadIgnoringLocalCacheData
        URLSession.shared.downloadTask(with: downloadRequest) {
            file, response, _ in
            // Without the status check an error page would be
            // saved and shared as if it were the IPA.
            guard let file,
                  (response as? HTTPURLResponse)?.statusCode == 200 else {
                DiagLog.record("settings_update_download_failed")
                DispatchQueue.main.async {
                    downloadingUpdate = false
                    updateStatus = "下载失败，点按版本号重试"
                }
                return
            }
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("YangApp.ipa")
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: file,
                                                 to: destination)
                DispatchQueue.main.async {
                    downloadingUpdate = false
                    updateStatus = "下载完成，选择签名软件打开"
                    shareItem = ShareItem(url: destination)
                }
            } catch {
                DispatchQueue.main.async {
                    downloadingUpdate = false
                    updateStatus = "下载失败，点按版本号重试"
                }
            }
        }.resume()
    }
}

// MARK: - Shared glass rows

/// One glass card per group over `YangBackground`; rows are
/// separated by hairlines instead of Form's grouped chrome.
private struct SettingsSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle(title)
            VStack(spacing: 0) { content() }
                .yangGroupedCard()
        }
    }
}

private struct SettingsRowDivider: View {
    var body: some View {
        // Inset to the text column, past the icon chip.
        YangRowDivider(inset: 42)
    }
}

private struct SettingsRowIcon: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(YangTheme.accent)
            .frame(width: 30, height: 30)
            .background(YangTheme.aurora.opacity(0.55),
                        in: RoundedRectangle(cornerRadius: 9,
                                             style: .continuous))
    }
}

private struct SettingsToggleRow: View {
    var title: String
    var symbol: String
    @Binding var isOn: Bool

    init(_ title: String, symbol: String, isOn: Binding<Bool>) {
        self.title = title
        self.symbol = symbol
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                SettingsRowIcon(symbol: symbol)
                Text(title)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct SettingsValueRow: View {
    var title: String
    var symbol: String
    var value: String

    init(_ title: String, symbol: String, value: String) {
        self.title = title
        self.symbol = symbol
        self.value = value
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingsRowIcon(symbol: symbol)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(YangTheme.secondary)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(YangTheme.secondary.opacity(0.7))
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

private struct SettingsActionRow: View {
    var title: String
    var symbol: String
    var action: () -> Void

    init(_ title: String, symbol: String,
         action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsRowIcon(symbol: symbol)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YangTheme.secondary.opacity(0.7))
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Wrapper instead of a retroactive `extension URL: Identifiable`,
/// which can collide with conformances from other modules.
private struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items,
                                 applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {}
}
