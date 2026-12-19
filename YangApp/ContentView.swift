import SwiftUI

/// App shell: every screen is native — home, notifications, remote
/// control, drive, admin. No web view, no JS bridge. Deep links
/// (notification / widget taps) map onto the native routes.
/// Pairing is owner-initiated from the remote page's + button
/// (four-digit code); no pairing dialog pops from a push.
struct ContentView: View {
    @StateObject private var store = HomeStore()
    @ObservedObject private var ongoing = OngoingStore.shared
    @StateObject private var approvals = ApprovalCenter()
    @State private var route: Route = .home
    @State private var activeSheet: Sheet?
    @State private var browserURL: BrowserURL?
    @AppStorage("yang-immersive") private var immersive = false
    /// Remote fullscreen (viewer-owned): the shell hides
    /// the status bar for it and must not clip its
    /// picture at the safe-area bounds.
    @ObservedObject private var remoteFullscreen =
        RemoteFullscreenState.shared
    /// Day/night preference, switched from the home header
    /// capsule (no settings row). Auto follows the system.
    @AppStorage(YangThemeMode.storageKey)
    private var themeModeRaw = YangThemeMode.auto.rawValue

    private var themeMode: YangThemeMode {
        YangThemeMode(rawValue: themeModeRaw) ?? .auto
    }

    enum Route: Equatable {
        case home
        case remote
        case cloud(CloudTab)
        case honor
        case accounting
        case admin
    }

    private enum Sheet: Identifiable {
        case settings, voice
        var id: Self { self }
    }

    var body: some View {
        ZStack {
            YangBackground()
            Group {
                switch route {
                case .home:
                    HomeView(
                        store: store,
                        onOpenRemote: { route = .remote },
                        onOpenCloud: { route = .cloud($0) },
                        onOpenHonor: { route = .honor },
                        onOpenAccounting: { route = .accounting },
                        onOpenSettings: { activeSheet = .settings })
                case .remote:
                    RemoteView { route = .home }
                case .cloud(let tab):
                    CloudView(initialTab: tab) {
                        route = .home
                    }
                    .id(tab)
                case .honor:
                    HonorView { route = .home }
                case .accounting:
                    AccountingView { route = .home }
                case .admin:
                    AdminView(store: store) { route = .home }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Never clip the remote page: this frame is
            // the safe area, and the viewer's picture
            // deliberately expands past it (bottom edge
            // in normal mode, the whole display in
            // fullscreen) -- clipping here cut the
            // picture's top/bottom off at the safe-area
            // bounds no matter what the viewer did.
            .clippedIf(route != .remote)
            .transition(.opacity)
            // Unified ongoing-task capsule: floats over every
            // page while something is in progress (backup /
            // upload / download / streaming / First operating).
            // On the remote page the agent task is already the
            // FirstStatusCapsule, so it is not duplicated.
            // Hidden on the remote page entirely: the list
            // has FirstStatusCapsule, and the viewer is a
            // fullscreen picture nothing may overlay (the
            // streaming task used to float over it). The
            // island still carries every task there.
            // Home carries ongoing status in its top-left live
            // capsule instead; other pages float it here.
            if let task = ongoing.top, route != .remote,
               route != .home {
                VStack {
                    OngoingCapsule(task: task,
                                   count: ongoing.tasks.count) {
                        route = task.route == "album"
                            ? .cloud(.album)
                            : task.route == "drive"
                                ? .cloud(.files) : .remote
                    }
                    Spacer()
                }
                .padding(.top, 8)
                .transition(.move(edge: .top)
                    .combined(with: .opacity))
            }
        }
        .animation(YangMotion.spring, value: ongoing.top?.id)
        .animation(YangMotion.page, value: route)
        .statusBarHidden(immersive
                         || remoteFullscreen.isFullscreen)
        // Home-header day/night preference; auto (nil) follows
        // the system. The dynamic YangTheme tokens do the rest.
        .preferredColorScheme(themeMode.colorScheme)
        .sheet(item: $activeSheet) { sheet in
            Group {
                switch sheet {
                case .settings:
                    SettingsView(store: store) {
                        activeSheet = nil
                        route = .admin
                    }
                case .voice:
                    // yang://voice：键盘语音兜底录音页，
                    // 打开自动录，识别后存 pending，
                    // 回原 App 打开键盘自动上屏。
                    VoiceCaptureView()
                }
            }
            // Sheets don't inherit the presenter's scheme.
            .yangThemeScheme()
        }
        .approvalDialogs(approvals)
        .inAppBrowser($browserURL)
        .onAppear {
            YangAPI.diag("app_launch")
            if let url = PendingDeepLink.consume() {
                open(url)
            }
        }
        .onOpenURL { url in open(url) }
        .onReceive(NotificationCenter.default.publisher(
            for: .yangOpenURL)) { note in
            if let url = note.object as? URL { open(url) }
        }
    }

    /// Notifications live in the home bottom sheet now;
    /// deep links land on home and pop the sheet (posted
    /// after home mounts so the receiver exists).
    private func openNotificationsSheet() {
        route = .home
        store.fetchHistory()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NotificationCenter.default.post(
                name: .yangHomeCard, object: "notifications")
        }
    }

    /// Route an incoming URL (notification tap, widget) onto the
    /// native screens. The server still sends web-shaped URLs in
    /// push payloads; they are only ever interpreted, never loaded.
    private func open(_ url: URL) {
        _ = PendingDeepLink.consume()
        // Route changes happen under an open sheet otherwise.
        activeSheet = nil
        browserURL = nil
        // Widget taps: yang://notifications|home|weather|sunset|server
        if url.scheme == "yang" {
            switch url.host {
            case "notifications":
                openNotificationsSheet()
            case "weather", "sunset", "server", "greeting":
                route = .home
                NotificationCenter.default.post(
                    name: .yangHomeCard, object: url.host)
            case "android-control":
                PendingRemoteNotification.autoConnect = true
                route = .remote
            case "remote":
                let query = URLComponents(url: url,
                    resolvingAgainstBaseURL: false)?
                    .queryItems ?? []
                PendingRemoteNotification.nid = query.first(
                    where: { $0.name == "nid" })?.value
                PendingRemoteNotification.pkg = query.first(
                    where: { $0.name == "pkg" })?.value
                route = .remote
            case "drive", "files": route = .cloud(.files)
            case "album": route = .cloud(.album)
            case "cloud": route = .cloud(
                url.path == "/album" ? .album : .files)
            case "honor": route = .honor
            case "accounting":
                if url.path == "/add" {
                    let query = URLComponents(url: url,
                        resolvingAgainstBaseURL: false)?
                        .queryItems ?? []
                    LedgerStore.pendingAdd = Dictionary(
                        query.map { ($0.name, $0.value ?? "") },
                        uniquingKeysWith: { _, last in last })
                }
                route = .accounting
            case "admin": route = .admin
            case "home": route = .home
            case "keyboard":
                // YANG 键盘工具栏跳回：直达键盘引导页
                // （启用步骤 + 语音授权）。
                UserDefaults.standard.set(
                    true, forKey: "yang-open-keyboard-guide")
                activeSheet = .settings
            case "voice":
                // 键盘语音兜底：直达录音页自动开始。
                activeSheet = .voice
            case "settings": activeSheet = .settings
            default:
                route = .home
            }
            return
        }
        // External links (e.g. from a push) browse in-app.
        if (url.scheme == "http" || url.scheme == "https"),
           url.host != "113.44.75.227" {
            browserURL = BrowserURL(url: url)
            return
        }
        let fragment = url.fragment ?? ""
        if fragment.hasPrefix("pair=") {
            // Legacy pairing push link: the approval channel is
            // retired; land on the remote page, where the +
            // button takes the four-digit code instead.
            route = .remote
            return
        }
        if fragment.hasPrefix("auth=") {
            // Legacy web-admin login link: backend is in-app only.
            route = .admin
            return
        }
        switch url.path {
        case "", "/":
            openNotificationsSheet()
        case "/tools/remote/", "/tools/remote":
            route = .remote
        case "/tools/drive/", "/tools/drive":
            route = .cloud(.files)
        case "/tools/album/", "/tools/album":
            route = .cloud(.album)
        case "/tools/cloud/", "/tools/cloud":
            route = .cloud(.album)
        case "/tools/honor/", "/tools/honor":
            route = .honor
        case "/tools/accounting/", "/tools/accounting":
            route = .accounting
        case "/admin/", "/admin":
            route = .admin
        default:
            // Unknown workbench path: notification sheet is
            // the safest landing spot (push taps are records).
            openNotificationsSheet()
        }
    }
}

private extension View {
    /// `.clipped()` only when `condition` holds (the
    /// remote page must paint past the safe-area frame).
    @ViewBuilder
    func clippedIf(_ condition: Bool) -> some View {
        if condition {
            clipped()
        } else {
            self
        }
    }
}
