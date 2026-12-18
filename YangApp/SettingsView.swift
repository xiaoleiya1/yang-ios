import SwiftUI
import AVFoundation
import Photos
import CoreLocation
import UserNotifications
import UIKit

/// Settings = this iPhone only: notification/keep-alive and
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
    @AppStorage("yang-keepalive-location") private var keepAliveLocation = false
    @AppStorage("yang-keepalive-audio") private var keepAliveAudio = true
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
                    VStack(spacing: YangLayout.sectionGap) {
                        adminEntry
                        localCard
                        permissionCard
                        aboutCard
                    }
                    .padding(.horizontal, YangLayout.margin)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 640)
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
        }
        .yangGroupedCard()
    }

    /// One 本机 card: notification/keep-alive + display switches.
    /// The notification switch also owns the Live Activity.
    private var localCard: some View {
        SettingsSection("本机") {
            // Three notification modes, server-stored. 自动 =
            // online in-app, offline Bark. Bark mode turns the
            // app's keep-alive/polling fully off.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    SettingsRowIcon(symbol: "bell.badge.fill")
                    Text("通知方式")
                    Spacer()
                }
                Picker("通知方式", selection: Binding(
                    get: { store.notificationsMode },
                    set: { store.setNotificationsMode($0) })) {
                    Text("自动").tag("auto")
                    Text("YANG软件").tag("yang")
                    Text("Bark").tag("bark")
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 8)
            SettingsRowDivider()
            SettingsToggleRow("通知接收", symbol: "bell.fill",
                              isOn: notificationsBinding)
            if !permissionHint.isEmpty {
                Button(permissionHint) { openSystemSettings() }
                    .font(.footnote)
                    .foregroundStyle(YangTheme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .buttonStyle(.plain)
            }
            SettingsRowDivider()
            SettingsToggleRow("静音音频保活", symbol: "waveform",
                              isOn: $keepAliveAudio)
                .onChange(of: keepAliveAudio) { _ in
                    KeepAliveManager.shared.apply()
                }
            SettingsRowDivider()
            SettingsToggleRow("定位保活", symbol: "location.fill",
                              isOn: $keepAliveLocation)
                .onChange(of: keepAliveLocation) { on in
                    // On + denied used to look enabled while
                    // doing nothing. Revert with a visible
                    // reason instead.
                    let status = CLLocationManager()
                        .authorizationStatus
                    if on, status == .denied
                        || status == .restricted {
                        keepAliveLocation = false
                        permissionHint = "定位已拒绝，去系统设置开启"
                        return
                    }
                    KeepAliveManager.shared.apply()
                }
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
            SettingsRowDivider()
            SettingsToggleRow("触感反馈", symbol: "hand.tap.fill",
                              isOn: $haptics)
        }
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
        URLSession.shared.dataTask(with: endpoint) { data, response, _ in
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
                if newer {
                    availableUpdate = (version: version, url: url)
                }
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
        URLSession.shared.downloadTask(with: update.url) {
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
