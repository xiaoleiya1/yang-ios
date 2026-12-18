import SwiftUI
import UIKit

/// Native admin （后台）: hard settings only, grouped and folded.
/// Each group is one compact header row (icon + title + summary
/// + chevron); tapping expands it in place, so future setting
/// groups append as one more header instead of a long vertical
/// wall of expanded rows (2026-12-17 user direction).
/// 安全 group holds exactly three things: 面容登录开关，
/// 面容匹配状态，后台密码修改. 推送控制 group: Bark /
/// YANG channel choice (default Bark), per-source enable
/// switches. 首页设置 group (second level only, never a
/// first-level entry): home card show/order, nav tiles
/// per row, nav show/order, custom nav pages with 介绍.
/// 锁屏密码
/// lives in 安卓远程控制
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
    /// nil = closed; .add / .edit(custom) for the nav sheet.
    @State private var navSheet: NavSheetKind?

    private enum NavSheetKind: Identifiable {
        case add
        case edit(HomeStore.CustomTool)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let tool): return "edit-" + tool.path
            }
        }
    }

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
                        homeGroup
                    }
                    .padding(.horizontal, YangLayout.margin)
                    .padding(.top, 2)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 900)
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
        .sheet(item: $navSheet) { kind in
            switch kind {
            case .add:
                NavPageSheet(store: store, toast: toast,
                             editing: nil)
                    .yangThemeScheme()
            case .edit(let tool):
                NavPageSheet(store: store, toast: toast,
                             editing: tool)
                    .yangThemeScheme()
            }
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

    private var pushGroup: some View {
        group(
            id: "push", icon: "bell.badge", title: "推送控制",
            summary: store.notificationsMode == "yang"
                ? "YANG" : "Bark") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("推送渠道")
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Picker("推送渠道", selection: Binding(
                        get: { store.notificationsMode },
                        set: { store.setNotificationsMode($0) })) {
                        Text("Bark").tag("bark")
                        Text("YANG").tag("yang")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                    .accessibilityLabel("推送渠道")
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
        let enabled = store.pushRules[source]?.enabled != false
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
            Toggle("", isOn: Binding(
                get: { enabled },
                set: { store.setPushRule(
                    source: source, enabled: $0) }))
                .labelsHidden()
                .tint(YangTheme.accent)
        }
        .padding(.vertical, 9)
    }

    // MARK: - 首页设置 (second level only)

    private static let homeCards: [(String, String, String)] = [
        ("greeting", "时间天气", "clock.fill"),
        ("notifications", "通知", "bell.fill"),
        ("sunset", "日落", "sunset.fill"),
        ("server", "服务器", "server.rack"),
    ]

    /// Built-in nav pages, same paths HomeView routes on.
    private static let builtinNav: [(String, String, String)] = [
        ("/tools/drive/", "网盘", "externaldrive.fill"),
        ("/tools/album/", "相册", "photo.on.rectangle.angled"),
        ("/tools/remote/", "远程控制", "display"),
        ("/tools/honor/", "荣耀", "storefront.fill"),
        ("/tools/accounting/", "记账", "yensign.circle.fill"),
    ]

    private struct NavItem: Identifiable {
        var path: String
        var name: String
        var symbol: String
        var description: String?
        var custom: HomeStore.CustomTool?
        var id: String { path }
    }

    /// Full nav list in saved order, hidden included —
    /// this is the list 首页设置 reorders.
    private var navItems: [NavItem] {
        var items = Self.builtinNav.map {
            NavItem(path: $0.0, name: $0.1, symbol: $0.2,
                    description: nil, custom: nil)
        }
        items += store.customTools.map {
            NavItem(path: $0.path, name: $0.name,
                    symbol: "safari",
                    description: $0.description, custom: $0)
        }
        let order = store.toolsOrder
        return items.sorted {
            (order.firstIndex(of: $0.path) ?? 999)
                < (order.firstIndex(of: $1.path) ?? 999)
        }
    }

    private var homeGroup: some View {
        let shownCards = Self.homeCards.filter {
            store.cardEnabled($0.0) }.count
        return group(
            id: "home", icon: "house", title: "首页设置",
            summary: "\(shownCards) 张卡片 · 导航每行 "
                + "\(store.navColumns) 个") {
            VStack(spacing: 0) {
                sectionLabel("首页卡片")
                ForEach(Array(store.cardsOrder.enumerated()),
                        id: \.element) { index, key in
                    if let card = Self.homeCards.first(
                        where: { $0.0 == key }) {
                        if index > 0 { YangRowDivider() }
                        homeCardRow(card, index: index,
                                    shownCards: shownCards)
                    }
                }
                YangRowDivider()
                sectionLabel("导航页")
                HStack(spacing: 8) {
                    Text("每行数量")
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Picker("每行数量", selection: Binding(
                        get: { store.navColumns },
                        set: { store.setNavColumns($0) })) {
                        Text("2 个").tag(2)
                        Text("3 个").tag(3)
                        Text("4 个").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                    .accessibilityLabel("导航每行数量")
                }
                .padding(.vertical, 11)
                ForEach(Array(navItems.enumerated()),
                        id: \.element.id) { index, item in
                    YangRowDivider()
                    navRow(item, index: index)
                }
                YangRowDivider()
                Button { navSheet = .add } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(YangTheme.accent)
                            .frame(width: 30, height: 30)
                            .glassCapsule(interactive: false)
                        Text("添加导航页")
                            .foregroundStyle(YangTheme.text)
                        Spacer(minLength: 8)
                        Text("名称 · 介绍 · 网址")
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onAppear { store.fetchSettings() }
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(YangTheme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }

    private func moveButtons(
        index: Int, count: Int,
        move: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            moveButton("chevron.up", disabled: index == 0) {
                move(-1)
            }
            moveButton("chevron.down",
                       disabled: index >= count - 1) {
                move(1)
            }
        }
    }

    private func moveButton(
        _ symbol: String, disabled: Bool,
        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(disabled
                    ? YangTheme.secondary.opacity(0.35)
                    : YangTheme.accent)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func homeCardRow(
        _ card: (String, String, String), index: Int,
        shownCards: Int) -> some View {
        let enabled = store.cardEnabled(card.0)
        return HStack(spacing: 12) {
            Image(systemName: card.2)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(YangTheme.accent)
                .frame(width: 30, height: 30)
                .glassCapsule(interactive: false)
            Text(card.1)
                .foregroundStyle(enabled ? YangTheme.text
                                         : YangTheme.secondary)
            Spacer(minLength: 8)
            moveButtons(index: index,
                        count: store.cardsOrder.count) {
                store.moveCard(card.0, by: $0)
            }
            Toggle("", isOn: Binding(
                get: { enabled },
                set: { store.setCardEnabled(card.0, $0) }))
                .labelsHidden()
                .tint(YangTheme.accent)
                // Keep at least one card on home.
                .disabled(enabled && shownCards <= 1)
        }
        .padding(.vertical, 9)
    }

    private func navRow(_ item: NavItem,
                        index: Int) -> some View {
        let shown = !store.hiddenTools.contains(item.path)
        let paths = navItems.map(\.path)
        return HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(YangTheme.accent)
                .frame(width: 30, height: 30)
                .glassCapsule(interactive: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .foregroundStyle(shown ? YangTheme.text
                                           : YangTheme.secondary)
                    .lineLimit(1)
                if let description = item.description,
                   !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let custom = item.custom {
                Button { navSheet = .edit(custom) } label: {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(YangTheme.accent)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑\(item.name)")
            }
            moveButtons(index: index, count: paths.count) {
                store.moveTool(item.path, in: paths, by: $0)
            }
            Toggle("", isOn: Binding(
                get: { shown },
                set: { store.setToolHidden(item.path, !$0) }))
                .labelsHidden()
                .tint(YangTheme.accent)
        }
        .padding(.vertical, 9)
    }
}

/// 添加/编辑自定义导航页：名称 + 介绍 + 网址，保存后
/// 出现在首页导航里，介绍显示在名称下面；点开在
/// 软件内浏览器打开，不跳 Safari。
private struct NavPageSheet: View {
    @ObservedObject var store: HomeStore
    var toast: ToastCenter
    var editing: HomeStore.CustomTool?

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var intro = ""
    @State private var address = ""
    @State private var confirmDelete = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && HomeView.customURL(address) != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                field("名称", text: $name)
                field("介绍（显示在名称下面）", text: $intro)
                field("网址，如 example.com", text: $address,
                      keyboard: .URL)
                Button {
                    save()
                } label: {
                    Text(editing == nil ? "添加" : "保存")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .yangGlassButton(prominent: true)
                .disabled(!canSave)
                if editing != nil {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("删除这个导航页")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .yangGlassButton()
                }
                Spacer()
            }
            .padding(YangLayout.margin)
            .background(YangBackground())
            .navigationTitle(editing == nil
                             ? "添加导航页" : "编辑导航页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let editing {
                    name = editing.name
                    intro = editing.description ?? ""
                    address = editing.path
                }
            }
            .alert("删除这个导航页？",
                   isPresented: $confirmDelete) {
                Button("删除", role: .destructive) {
                    if let editing {
                        store.deleteCustomTool(editing.path)
                        toast.show("已删除\(editing.name)")
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func field(_ title: String, text: Binding<String>,
                       keyboard: UIKeyboardType = .default)
        -> some View {
        TextField(title, text: text)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassCapsule()
    }

    private func save() {
        let tool = HomeStore.CustomTool(
            name: name.trimmingCharacters(in: .whitespaces),
            description: intro.trimmingCharacters(
                in: .whitespaces),
            path: address.trimmingCharacters(
                in: .whitespaces))
        store.saveCustomTool(tool, replacing: editing?.path)
        toast.show(editing == nil
                   ? "已添加\(tool.name)" : "已保存\(tool.name)")
        dismiss()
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
