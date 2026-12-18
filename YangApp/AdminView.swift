import SwiftUI
import UIKit

/// Native admin （后台）: hard settings only, grouped and folded.
/// Each group is one compact header row (icon + title + summary
/// + chevron); tapping expands it in place, so future setting
/// groups append as one more header instead of a long vertical
/// wall of expanded rows (2026-12-17 user direction).
/// 安全 group holds exactly three things: 面容登录开关，
/// 面容匹配状态，后台密码修改. 推送控制 group: mode
/// （自动/仅YANG/仅Bark), iOS online state, per-source
/// enable + channel. 锁屏密码 lives in 安卓远程控制
/// (popup-guided when needed), server status on home.
struct AdminView: View {
    @ObservedObject var store: HomeStore
    var onBack: () -> Void

    @StateObject private var toast = ToastCenter()
    @State private var unlocked = false
    @State private var expanded: Set<String> = ["security"]
    @State private var faceLogin = YangAPI.faceLoginEnabled
    @State private var securityTick = 0
    @State private var showPasswordSheet = false

    var body: some View {
        VStack(spacing: 0) {
            NativePageHeader(title: "后台", onBack: onBack)
            if !unlocked {
                AuthGateView(title: "后台", requireFace: true) {
                    unlocked = true
                }
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        securityGroup
                        pushGroup
                    }
                    .padding(.horizontal, YangLayout.margin)
                    .padding(.top, 2)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(YangBackground())
        .toastOverlay(toast)
        .sheet(isPresented: $showPasswordSheet) {
            ChangePasswordSheet(toast: toast)
                .yangThemeScheme()
        }
    }

    // MARK: - Foldable group chrome (extensible)

    /// One compact group: header row always visible, rows fold
    /// away. Add a future group by adding one call like
    /// `securityGroup` — no page restructure needed.
    private func group<Content: View>(
        id: String, icon: String, title: String, summary: String,
        @ViewBuilder content: () -> Content) -> some View {
        let open = expanded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(YangMotion.spring) {
                    if open { expanded.remove(id) }
                    else { expanded.insert(id) }
                }
                YangAPI.haptic()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(YangTheme.accent)
                        .frame(width: 34, height: 34)
                        .glassCapsule(interactive: false)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.text)
                    Spacer(minLength: 8)
                    if !open {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(YangTheme.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                YangRowDivider()
                content()
            }
        }
        .yangGroupedCard()
        .animation(YangMotion.spring, value: open)
    }

    private func row<Content: View>(
        _ title: String,
        @ViewBuilder trailing: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(YangTheme.text)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 11)
    }

    // MARK: - 安全 (exactly three items)

    private var securityGroup: some View {
        let matched = YangAPI.faceMatched
        return group(
            id: "security", icon: "lock.shield", title: "安全",
            summary: (faceLogin ? "面容登录开" : "面容登录关")
                + " · " + (matched ? "已匹配" : "未匹配")) {
            VStack(spacing: 0) {
                row("开启面容登录") {
                    Toggle("", isOn: $faceLogin)
                        .labelsHidden()
                        .tint(YangTheme.accent)
                        .onChange(of: faceLogin) { on in
                            YangAPI.faceLoginEnabled = on
                            YangAPI.diag("face_login_toggle",
                                         on ? "on" : "off")
                            toast.show(on ? "面容登录已开启"
                                          : "面容登录已关闭，用后台密码进入")
                        }
                }
                YangRowDivider()
                row("当前设备面容") {
                    if matched {
                        Label("已匹配", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(YangTheme.accent)
                    } else {
                        Button("匹配") {
                            Task {
                                if await FaceAuth.authenticate(
                                    reason: "匹配当前面容") {
                                    YangAPI.faceMatched = true
                                    securityTick += 1
                                    toast.show("面容已匹配")
                                } else {
                                    toast.show("面容验证未通过")
                                }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.accent)
                        .yangGlassButton()
                    }
                }
                YangRowDivider()
                Button { showPasswordSheet = true } label: {
                    HStack(spacing: 12) {
                        Text("后台密码")
                            .foregroundStyle(YangTheme.text)
                        Spacer(minLength: 8)
                        Text("修改")
                            .font(.subheadline)
                            .foregroundStyle(YangTheme.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(YangTheme.secondary)
                    }
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .id(securityTick)
        }
    }

    // MARK: - 推送控制

    private static let pushSources: [(String, String, String)] = [
        ("gmail", "邮箱", "envelope.fill"),
        ("android", "安卓通知", "iphone.gen3.radiowaves.left.and.right"),
        ("drive", "网盘", "externaldrive.fill"),
        ("album", "相册", "photo.on.rectangle.angled"),
        ("honor", "荣耀", "storefront.fill"),
        ("accounting", "记账", "yensign.circle.fill"),
        ("system", "系统", "gearshape.fill"),
        ("server", "服务器", "server.rack"),
        ("first", "First 消息", "sparkles"),
        ("pair", "配对请求", "link"),
    ]

    private var modeLabel: String {
        switch store.notificationsMode {
        case "yang": return "仅YANG"
        case "bark": return "仅Bark"
        default: return "自动"
        }
    }

    private var pushGroup: some View {
        group(
            id: "push", icon: "bell.badge", title: "推送控制",
            summary: modeLabel + " · "
                + (store.iosOnline ? "软件在线" : "软件离线")) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("推送渠道")
                            .foregroundStyle(YangTheme.text)
                        Spacer()
                        Circle()
                            .fill(store.iosOnline
                                  ? YangTheme.accent : YangTheme.secondary)
                            .frame(width: 8, height: 8)
                        Text(store.iosOnline ? "软件在线" : "软件离线")
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    Picker("推送渠道", selection: Binding(
                        get: { store.notificationsMode },
                        set: { store.setNotificationsMode($0) })) {
                        Text("自动").tag("auto")
                        Text("仅YANG").tag("yang")
                        Text("仅Bark").tag("bark")
                    }
                    .pickerStyle(.segmented)
                    Text("自动：软件在线走软件接收，离线走 Bark")
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                }
                .padding(.vertical, 11)
                ForEach(Self.pushSources, id: \.0) { source, label, symbol in
                    YangRowDivider()
                    pushSourceRow(source: source, label: label,
                                  symbol: symbol)
                }
            }
            .onAppear { store.fetchSettings() }
        }
    }

    private func pushSourceRow(source: String, label: String,
                               symbol: String) -> some View {
        let rule = store.pushRules[source]
        let enabled = rule?.enabled != false
        let channel = rule?.channel ?? "auto"
        return HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(YangTheme.accent)
                .frame(width: 30, height: 30)
                .glassCapsule(interactive: false)
            Text(label)
                .foregroundStyle(enabled ? YangTheme.text
                                         : YangTheme.secondary)
            Spacer(minLength: 8)
            if enabled {
                Picker("", selection: Binding(
                    get: { channel },
                    set: { store.setPushRule(
                        source: source, enabled: true,
                        channel: $0) })) {
                    Text("跟随").tag("auto")
                    Text("YANG").tag("yang")
                    Text("Bark").tag("bark")
                }
                .pickerStyle(.segmented)
                .frame(width: 168)
            }
            Toggle("", isOn: Binding(
                get: { enabled },
                set: { store.setPushRule(
                    source: source, enabled: $0,
                    channel: channel) }))
                .labelsHidden()
                .tint(YangTheme.accent)
        }
        .padding(.vertical, 9)
    }
}

/// 修改后台密码： old + new (+ confirm), verified server-side
/// against the stored hash; the paired token keeps working.
private struct ChangePasswordSheet: View {
    var toast: ToastCenter

    @Environment(\.dismiss) private var dismiss
    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var busy = false
    @State private var error = ""

    private var canSubmit: Bool {
        !busy && !oldPassword.isEmpty
            && newPassword.count >= 6
            && newPassword == confirmPassword
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                field("老密码", text: $oldPassword)
                field("新密码（至少 6 位）", text: $newPassword)
                field("再输一次新密码", text: $confirmPassword)
                if !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    Task { await submit() }
                } label: {
                    Text(busy ? "修改中…" : "修改密码")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .yangGlassButton(prominent: true)
                .disabled(!canSubmit)
                Spacer()
            }
            .padding(YangLayout.margin)
            .background(YangBackground())
            .navigationTitle("后台密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func field(_ title: String,
                       text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textContentType(.password)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassCapsule()
    }

    private func submit() async {
        busy = true
        error = ""
        defer { busy = false }
        do {
            try await YangAPI.changeAdminPassword(
                old: oldPassword, new: newPassword)
            oldPassword = ""
            newPassword = ""
            confirmPassword = ""
            toast.show("后台密码已修改")
            dismiss()
        } catch let e {
            error = YangAPI.friendly(e)
            YangAPI.diag("admin_password_change_failed", error)
        }
    }
}
