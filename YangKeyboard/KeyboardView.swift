import SwiftUI
import UIKit

/// YANG 键盘主界面（6.2 按微信输入法截图重做）：
/// 浅灰底 + 白键（圆角 10、轻阴影）+ 灰功能键，
/// 深色模式适配；默认九宫格（T9），可切 26 键拼音 /
/// 英文 26 键（键盘选择面板，持久化）。
/// 工具栏默认只放少数白色圆形图标按钮（左上展开 +
/// Y 标识 + 语音/表情/剪贴板 + 右侧收起），可在
/// 「定制工具栏」里勾选增减，持久化到 App Group。
/// 左上按钮展开 4×2 大卡功能面板，再点收回键盘。
///
/// 输入上屏链路（6.1「输入不了」修复，见报告）：
/// - 拼音/T9 组字时候选栏必现，首选可点、空格上屏
///   首选；词库无候选时组字串本身就是可点候选，
///   永远有上屏出口，不会敲了没反应。
/// - 工具栏去掉 iOS 26 interactive glass 覆盖层
///   （扩展里可能吞/延迟点击），全部普通 Button +
///   全键面 contentShape。
/// - 键高用弹性布局填满，不再固定高度算溢出裁切。
/// - 控制器不再每次出现重建 rootView（会清组字与
///   状态），且关掉 hosting 安全区内缩（底行被顶出
///   可点区域）。打字不需要完全访问。

enum KBLayout: String, CaseIterable {
    case t9, qwerty, english
    var label: String {
        switch self {
        case .t9: return "九宫格"
        case .qwerty: return "26键拼音"
        case .english: return "英文"
        }
    }
    var detail: String {
        switch self {
        case .t9: return "默认 · 按数字键组拼音选词"
        case .qwerty: return "全键盘敲拼音选词"
        case .english: return "26键英文直接上屏"
        }
    }
}

enum KBPanel: Equatable {
    case feature, emoji, clipboard, phrases, handwriting
    case voice, settings, keyboardSelect, customize, numbers
}

enum KBOneHand: String, CaseIterable {
    case none, left, right
    var label: String {
        switch self {
        case .none: return "全宽"
        case .left: return "靠左"
        case .right: return "靠右"
        }
    }
}

/// 可增减的工具栏工具（定制工具栏勾选，顺序固定）。
enum KBTool: String, CaseIterable {
    case voice, emoji, clipboard, phrases, handwriting
    case keyboardSelect, home, remote, drive, honor
    case accounting, settings

    var label: String {
        switch self {
        case .voice: return "语音"
        case .emoji: return "表情"
        case .clipboard: return "剪贴板"
        case .phrases: return "常用语"
        case .handwriting: return "手写找字"
        case .keyboardSelect: return "键盘选择"
        case .home: return "主页"
        case .remote: return "远程"
        case .drive: return "网盘"
        case .honor: return "荣耀"
        case .accounting: return "记账"
        case .settings: return "键盘设置"
        }
    }
    var symbol: String {
        switch self {
        case .voice: return "mic.fill"
        case .emoji: return "face.smiling"
        case .clipboard: return "doc.on.clipboard"
        case .phrases: return "text.bubble"
        case .handwriting: return "pencil.and.scribble"
        case .keyboardSelect: return "keyboard"
        case .home: return "house.fill"
        case .remote: return "display"
        case .drive: return "externaldrive.fill"
        case .honor: return "storefront.fill"
        case .accounting: return "yensign.circle.fill"
        case .settings: return "slider.horizontal.3"
        }
    }
}

/// 键盘设置，存 App Group 与主 App 共享
/// （无完全访问时退回标准 defaults，照样持久化在本机）。
final class KBSettings: ObservableObject {
    static let suite = "group.com.yang.workbench"
    private let defaults: UserDefaults

    @Published var height: Double {
        didSet { defaults.set(height, forKey: "yang-kb-height") }
    }
    @Published var oneHand: KBOneHand {
        didSet {
            defaults.set(oneHand.rawValue,
                         forKey: "yang-kb-onehand")
        }
    }
    @Published var floating: Bool {
        didSet {
            defaults.set(floating, forKey: "yang-kb-floating")
        }
    }
    /// 默认九宫格；用户在键盘选择里改过才变。
    @Published var layout: KBLayout {
        didSet {
            defaults.set(layout.rawValue,
                         forKey: "yang-kb-layout")
        }
    }
    /// 工具栏显示哪些工具（默认语音/表情/剪贴板）。
    @Published var toolbarTools: [KBTool] {
        didSet {
            defaults.set(toolbarTools.map(\.rawValue),
                         forKey: "yang-kb-toolbar-tools")
        }
    }

    init() {
        defaults = UserDefaults(suiteName: Self.suite) ?? .standard
        let h = defaults.double(forKey: "yang-kb-height")
        height = h >= 250 && h <= 390 ? h : 308
        oneHand = KBOneHand(
            rawValue: defaults.string(
                forKey: "yang-kb-onehand") ?? "") ?? .none
        floating = defaults.bool(forKey: "yang-kb-floating")
        layout = KBLayout(
            rawValue: defaults.string(
                forKey: "yang-kb-layout") ?? "") ?? .t9
        if let saved = defaults.stringArray(
            forKey: "yang-kb-toolbar-tools") {
            toolbarTools = KBTool.allCases.filter {
                saved.contains($0.rawValue)
            }
        } else {
            toolbarTools = [.voice, .emoji, .clipboard]
        }
    }

    func toggleTool(_ tool: KBTool) {
        if toolbarTools.contains(tool) {
            toolbarTools.removeAll { $0 == tool }
        } else {
            toolbarTools = KBTool.allCases.filter {
                toolbarTools.contains($0) || $0 == tool
            }
        }
    }

    static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: suite) ?? .standard
    }
}

/// 视图 → 控制器动作。完全访问/切键盘键/回车文案用
/// 闭包现读，控制器只建一次 rootView，不清状态。
struct KBActions {
    var insert: (String) -> Void
    var deleteBackward: () -> Void
    var nextKeyboard: () -> Void
    var dismissKeyboard: () -> Void
    var openURL: (String) -> Void
    var setHeight: (Double) -> Void
    var fullAccess: () -> Bool
    var switchKey: () -> Bool
    var returnText: () -> String

    var hasFullAccess: Bool { fullAccess() }
    var needsSwitchKey: Bool { switchKey() }
    var returnLabel: String { returnText() }
}

/// 双端统一规格（iOS/安卓同数值）：浅灰底 #E9EBEF、
/// 白键 #FFFFFF、灰功能键 #D3D7DE、键圆角 10、
/// 工具栏白圆钮 36、功能面板 4×2 白卡圆角 16；
/// 深色底 #1C1C1E / 白键位 #2C2C2E / 灰键 #3A3A3C。
enum KBColor {
    private static func dyn(_ light: (CGFloat, CGFloat, CGFloat),
                            _ dark: (CGFloat, CGFloat, CGFloat))
        -> Color {
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark
                ? dark : light
            return UIColor(red: c.0 / 255, green: c.1 / 255,
                           blue: c.2 / 255, alpha: 1)
        })
    }
    static let background = dyn((233, 235, 239), (28, 28, 30))
    static let keyWhite = dyn((255, 255, 255), (44, 44, 46))
    static let keyGray = dyn((211, 215, 222), (58, 58, 60))
    static let text = dyn((17, 24, 39), (242, 242, 247))
    static let secondary = dyn((107, 114, 128), (174, 174, 178))
    static let accent = dyn((7, 193, 96), (7, 193, 96))
}

struct KeyboardView: View {
    @ObservedObject var settings: KBSettings
    @StateObject private var voice = VoiceInput()
    @ObservedObject private var voiceModels = VoiceModelStore.shared
    var actions: KBActions

    @State private var panel: KBPanel?
    @State private var composition = ""
    @State private var t9Digits = ""
    @State private var englishWord = ""
    @State private var shifted = false
    @State private var symbolPage = 0
    @State private var emojiCategory = 0
    @State private var clipItems: [String] = []
    @State private var customPhrases: [String] = []
    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var lookupPinyin = ""

    private var composing: Bool {
        panel == nil && (!composition.isEmpty
            || !t9Digits.isEmpty || !englishWord.isEmpty)
    }

    /// 候选：词库结果 + 兜底（组字串本身可上屏）。
    private var candidates: [String] {
        switch settings.layout {
        case .english:
            return PinyinLexicon.englishCandidates(
                for: englishWord)
        case .qwerty:
            var list = PinyinLexicon.candidates(for: composition)
            if !composition.isEmpty,
               !list.contains(composition) {
                list.append(composition)
            }
            return list
        case .t9:
            var list = PinyinLexicon.t9Candidates(for: t9Digits)
            if !t9Digits.isEmpty, !list.contains(t9Digits) {
                list.append(t9Digits)
            }
            return list
        }
    }

    var body: some View {
        GeometryReader { geo in
            let totalW = geo.size.width
            let contentW: CGFloat = settings.floating
                ? min(totalW - 16, 430)
                : settings.oneHand == .none
                    ? totalW : totalW * 0.84
            let alignment: Alignment = settings.floating
                ? .center
                : settings.oneHand == .left ? .leading
                : settings.oneHand == .right ? .trailing : .center
            ZStack(alignment: alignment) {
                KBColor.background
                VStack(spacing: 5) {
                    toolbar
                    if composing { candidateBar }
                    panelView
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                }
                .padding(.horizontal, settings.floating ? 10 : 6)
                .padding(.vertical, settings.floating ? 8 : 5)
                .frame(width: contentW,
                       height: CGFloat(settings.height))
                .background(KBColor.background)
                .clipShape(RoundedRectangle(
                    cornerRadius: settings.floating ? 24 : 0,
                    style: .continuous))
                .padding(.horizontal, settings.floating ? 8 : 0)
            }
            .frame(width: totalW,
                   height: CGFloat(settings.height))
        }
        .frame(height: CGFloat(settings.height))
        .onAppear { loadCustomPhrases() }
        .onDisappear { voice.cancel() }
    }

    // MARK: - 工具栏（白色圆形图标，默认少数）

    private var toolbar: some View {
        HStack(spacing: 8) {
            circleButton(
                symbol: panel == .feature
                    ? "chevron.down" : "chevron.up",
                label: panel == .feature
                    ? "收回键盘" : "展开功能") {
                togglePanel(.feature)
            }
            Button {
                togglePanel(.feature)
            } label: {
                YangMark(size: 34)
                    .clipShape(Circle())
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(KBKeyButtonStyle())
            .accessibilityLabel("YANG 功能")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(settings.toolbarTools, id: \.self) {
                        tool in
                        circleButton(
                            symbol: tool.symbol,
                            label: tool.label,
                            active: isActive(tool)) {
                            runTool(tool)
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            if actions.needsSwitchKey {
                circleButton(symbol: "globe",
                             label: "切换键盘") {
                    actions.nextKeyboard()
                }
            }
            circleButton(symbol: "chevron.down",
                         label: panel == nil
                             ? "收起键盘" : "返回键盘") {
                if panel != nil {
                    closePanel()
                } else {
                    actions.dismissKeyboard()
                }
            }
        }
        .frame(height: 40)
    }

    private func circleButton(symbol: String, label: String,
                              active: Bool = false,
                              action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? Color.white
                                 : KBColor.text)
                .frame(width: 36, height: 36)
                .background(active ? KBColor.accent
                            : KBColor.keyWhite, in: Circle())
                .shadow(color: .black.opacity(0.06),
                        radius: 2, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(KBKeyButtonStyle())
        .accessibilityLabel(label)
    }

    private func isActive(_ tool: KBTool) -> Bool {
        switch tool {
        case .voice: return panel == .voice
        case .emoji: return panel == .emoji
        case .clipboard: return panel == .clipboard
        case .phrases: return panel == .phrases
        case .handwriting: return panel == .handwriting
        case .keyboardSelect: return panel == .keyboardSelect
        case .settings: return panel == .settings
        default: return false
        }
    }

    private func runTool(_ tool: KBTool) {
        switch tool {
        case .voice: togglePanel(.voice)
        case .emoji: togglePanel(.emoji)
        case .clipboard:
            togglePanel(.clipboard); loadClipboard()
        case .phrases: togglePanel(.phrases)
        case .handwriting: togglePanel(.handwriting)
        case .keyboardSelect: togglePanel(.keyboardSelect)
        case .settings: togglePanel(.settings)
        case .home: actions.openURL("yang://home")
        case .remote: actions.openURL("yang://remote")
        case .drive: actions.openURL("yang://drive")
        case .honor: actions.openURL("yang://honor")
        case .accounting: actions.openURL("yang://accounting")
        }
    }

    private func togglePanel(_ target: KBPanel) {
        if panel == .voice && target != .voice { voice.cancel() }
        panel = panel == target ? nil : target
    }

    private func closePanel() {
        if panel == .voice { voice.cancel() }
        panel = nil
    }

    private func openPanel(_ target: KBPanel) {
        if panel == .voice && target != .voice { voice.cancel() }
        panel = target
        if target == .clipboard { loadClipboard() }
    }

    // MARK: - 候选栏 / 语音条

    private var candidateBar: some View {
        HStack(spacing: 6) {
            Text(settings.layout == .t9 ? t9Digits
                 : settings.layout == .english
                     ? englishWord : composition)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(KBColor.keyWhite, in: Capsule())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(candidates, id: \.self) { cand in
                        Button {
                            pickCandidate(cand)
                        } label: {
                            Text(cand)
                                .font(.body)
                                .foregroundStyle(KBColor.text)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    KBColor.keyWhite,
                                    in: RoundedRectangle(
                                        cornerRadius: 10,
                                        style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KBKeyButtonStyle())
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .frame(height: 38)
    }

    /// 长按空格录音时显示在按键上方：实时文字 + 停止上屏
    /// （松手也会结束上屏，按钮是兜底）。
    private var listeningBar: some View {
        HStack(spacing: 8) {
            Circle().fill(Color.red)
                .frame(width: 9, height: 9)
            Text(voice.transcript.isEmpty
                 ? "正在听…松手上屏" : voice.transcript)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.text)
                .lineLimit(1)
            Spacer()
            Button("停止上屏") { finishVoiceInsert() }
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(KBColor.accent, in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(KBColor.keyWhite,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
    }

    private func pickCandidate(_ cand: String) {
        haptic()
        switch settings.layout {
        case .english:
            for _ in englishWord { actions.deleteBackward() }
            actions.insert(cand + " ")
            englishWord = ""
        case .qwerty:
            actions.insert(cand)
            composition = ""
        case .t9:
            actions.insert(cand)
            t9Digits = ""
        }
    }

    private func haptic() {
        guard actions.hasFullAccess else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func clearComposition() {
        composition = ""
        t9Digits = ""
        englishWord = ""
    }

    /// 组字未上屏时先上屏首选（标点/换行前调用）。
    private func commitFirstCandidate() {
        if settings.layout == .qwerty, !composition.isEmpty {
            actions.insert(candidates.first ?? composition)
            composition = ""
        } else if settings.layout == .t9, !t9Digits.isEmpty {
            // 首选若是数字串兜底，标点前不上屏数字。
            if let first = candidates.first,
               first != t9Digits {
                actions.insert(first)
            }
            t9Digits = ""
        }
        englishWord = ""
    }

    // MARK: - 面板分发

    @ViewBuilder
    private var panelView: some View {
        switch panel {
        case .none:
            VStack(spacing: 5) {
                if voice.isListening { listeningBar }
                keyboardKeys
            }
        case .feature: featurePanel
        case .keyboardSelect: keyboardSelectPanel
        case .customize: customizePanel
        case .numbers: numberKeys
        case .emoji: emojiPanel
        case .clipboard: clipboardPanel
        case .phrases: phrasesPanel
        case .handwriting: handwritingPanel
        case .voice: voicePanel
        case .settings: settingsPanel
        }
    }

    @ViewBuilder
    private var keyboardKeys: some View {
        switch settings.layout {
        case .t9: t9Keys
        case .qwerty, .english: letterKeys
        }
    }

    private func panelHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.text)
            Spacer()
            Button("返回键盘") { closePanel() }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KBColor.accent)
                .buttonStyle(.plain)
        }
        .frame(height: 30)
    }

    // MARK: - 左上展开：4×2 大卡功能面板（图1式）

    private var featurePanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                circleButton(symbol: "chevron.up",
                             label: "收回键盘") {
                    closePanel()
                }
                Spacer()
                Button {
                    actions.openURL("yang://home")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 13,
                                          weight: .semibold))
                        Text("YANG 主页")
                            .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(KBColor.text)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(KBColor.keyWhite, in: Capsule())
                    .shadow(color: .black.opacity(0.06),
                            radius: 2, y: 1)
                    .contentShape(Capsule())
                }
                .buttonStyle(KBKeyButtonStyle())
                circleButton(symbol: "slider.horizontal.3",
                             label: "定制工具栏") {
                    openPanel(.customize)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(
                    .flexible(), spacing: 8), count: 4),
                spacing: 8) {
                featureCard("mic.fill", "语音转文字") {
                    openPanel(.voice)
                }
                featureCard("face.smiling", "表情") {
                    openPanel(.emoji)
                }
                featureCard("keyboard", "键盘选择") {
                    openPanel(.keyboardSelect)
                }
                featureCard("slider.horizontal.3", "定制工具栏") {
                    openPanel(.customize)
                }
                featureCard("doc.on.clipboard", "剪贴板") {
                    openPanel(.clipboard)
                }
                featureCard("text.bubble", "常用语") {
                    openPanel(.phrases)
                }
                featureCard("pencil.and.scribble", "手写找字") {
                    openPanel(.handwriting)
                }
                featureCard("house.fill", "YANG 主页") {
                    actions.openURL("yang://home")
                }
            }
            HStack(spacing: 5) {
                Circle().fill(KBColor.secondary)
                    .frame(width: 6, height: 6)
                Circle().fill(KBColor.keyGray)
                    .frame(width: 6, height: 6)
            }
            Spacer(minLength: 0)
        }
    }

    private func featureCard(_ symbol: String, _ label: String,
                             action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(KBColor.text)
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(KBColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 74)
            .background(KBColor.keyWhite,
                        in: RoundedRectangle(
                            cornerRadius: 16,
                            style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - 键盘选择（九宫格 / 26键 / 英文，持久化）

    private var keyboardSelectPanel: some View {
        VStack(spacing: 8) {
            panelHeader("键盘选择")
            ForEach(KBLayout.allCases, id: \.self) { layout in
                Button {
                    settings.layout = layout
                    clearComposition()
                    closePanel()
                    haptic()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: layout == .t9
                              ? "grid" : "keyboard")
                            .font(.system(size: 20,
                                          weight: .medium))
                            .foregroundStyle(KBColor.text)
                            .frame(width: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(layout.label)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(KBColor.text)
                            Text(layout.detail)
                                .font(.footnote)
                                .foregroundStyle(KBColor.secondary)
                        }
                        Spacer()
                        if settings.layout == layout {
                            Image(systemName:
                                    "checkmark.circle.fill")
                                .font(.system(size: 21))
                                .foregroundStyle(KBColor.accent)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(KBKeyButtonStyle())
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 定制工具栏（勾选增减，持久化）

    private var customizePanel: some View {
        VStack(spacing: 6) {
            panelHeader("定制工具栏")
            Text("勾选的工具显示在顶部工具栏；左上展开和右侧收起固定。")
                .font(.footnote)
                .foregroundStyle(KBColor.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(showsIndicators: false) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(
                        .flexible(), spacing: 8), count: 3),
                    spacing: 8) {
                    ForEach(KBTool.allCases, id: \.self) { tool in
                        let selected = settings.toolbarTools
                            .contains(tool)
                        Button {
                            settings.toggleTool(tool)
                            haptic()
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: tool.symbol)
                                    .font(.system(
                                        size: 19,
                                        weight: .medium))
                                Text(tool.label)
                                    .font(.footnote)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(selected
                                ? Color.white : KBColor.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 58)
                            .background(
                                selected ? KBColor.accent
                                    : KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 14,
                                    style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(KBKeyButtonStyle())
                        .accessibilityLabel(
                            "\(tool.label)\(selected ? "已显示" : "未显示")")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 九宫格（默认，图2式）
    // 左列标点灰键，中间 3×3 白键（数字小字右上角），
    // 右列删除/重输/表情灰键，底行符号/123/空格/中英/换行。
    // 组字：按数字键累积数字串，候选按拼音数字编码
    // 匹配词库（PinyinLexicon.t9Candidates），点候选或
    // 空格上屏首选；重输清组合串。

    private var t9Keys: some View {
        let center: [[(String, String)]] = [
            [("@#", "1"), ("ABC", "2"), ("DEF", "3")],
            [("GHI", "4"), ("JKL", "5"), ("MNO", "6")],
            [("PQRS", "7"), ("TUV", "8"), ("WXYZ", "9")],
        ]
        let punct = ["，", "。", "？", "！"]
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                VStack(spacing: 6) {
                    ForEach(punct, id: \.self) { p in
                        grayKey(text: p) {
                            insertPunctuation(p)
                        }
                    }
                }
                .frame(width: 52)
                VStack(spacing: 6) {
                    ForEach(Array(center.enumerated()),
                            id: \.offset) { item in
                        HStack(spacing: 6) {
                            ForEach(item.element, id: \.1) { key in
                                t9Key(label: key.0, digit: key.1)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                VStack(spacing: 6) {
                    DeleteKeyView(fill: KBColor.keyGray,
                                  textColor: KBColor.text) {
                        tapDelete()
                    }
                    .frame(maxHeight: .infinity)
                    grayKey(text: "重输") {
                        haptic()
                        t9Digits = ""
                        composition = ""
                    }
                    .frame(maxHeight: .infinity)
                    grayKey(symbol: "face.smiling") {
                        openPanel(.emoji)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(width: 58)
            }
            .frame(maxHeight: .infinity)
            bottomRow
        }
    }

    private func t9Key(label: String, digit: String)
        -> some View {
        Button {
            haptic()
            if digit == "1" {
                openPanel(.numbers)
            } else {
                t9Digits += digit
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Text(label)
                    .font(.system(size: 19, weight: .medium,
                                  design: .rounded))
                    .foregroundStyle(KBColor.text)
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                Text(digit)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(KBColor.secondary)
                    .padding(.top, 4)
                    .padding(.trailing, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KBColor.keyWhite,
                        in: RoundedRectangle(
                            cornerRadius: 10,
                            style: .continuous))
            .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - 26 键（拼音 / 英文）

    private var letterKeys: some View {
        VStack(spacing: 6) {
            keyRow(Array("qwertyuiop"))
            keyRow(Array("asdfghjkl"))
                .padding(.horizontal, 14)
            HStack(spacing: 5) {
                if settings.layout == .english {
                    grayKey(symbol: shifted
                            ? "shift.fill" : "shift",
                            active: shifted) {
                        shifted.toggle()
                    }
                    .frame(width: 46)
                } else {
                    grayKey(text: "重输") {
                        haptic()
                        composition = ""
                    }
                    .frame(width: 46)
                }
                ForEach(Array("zxcvbnm"), id: \.self) { ch in
                    letterKey(ch)
                }
                DeleteKeyView(fill: KBColor.keyGray,
                              textColor: KBColor.text) {
                    tapDelete()
                }
                .frame(width: 46)
            }
            .frame(maxHeight: .infinity)
            bottomRow
        }
    }

    private func keyRow(_ letters: [Character]) -> some View {
        HStack(spacing: 5) {
            ForEach(letters, id: \.self) { letterKey($0) }
        }
        .frame(maxHeight: .infinity)
    }

    private func letterKey(_ ch: Character) -> some View {
        let label = settings.layout == .english && shifted
            ? String(ch).uppercased() : String(ch)
        return Button {
            tapLetter(ch)
        } label: {
            Text(label)
                .font(.system(size: 21, design: .rounded))
                .foregroundStyle(KBColor.text)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .background(KBColor.keyWhite,
                            in: RoundedRectangle(
                                cornerRadius: 10,
                                style: .continuous))
                .shadow(color: .black.opacity(0.07),
                        radius: 1, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
    }

    private func tapLetter(_ ch: Character) {
        haptic()
        if settings.layout == .qwerty {
            composition.append(ch)
        } else {
            let s = shifted ? String(ch).uppercased()
                : String(ch)
            actions.insert(s)
            englishWord += String(ch)
            if shifted { shifted = false }
        }
    }

    /// 灰功能键（图2左/右列与底行两侧）。
    private func grayKey(text: String? = nil,
                         symbol: String? = nil,
                         active: Bool = false,
                         action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                } else {
                    Text(text ?? "")
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .foregroundStyle(active ? Color.white : KBColor.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(active ? KBColor.accent
                        : KBColor.keyGray,
                        in: RoundedRectangle(
                            cornerRadius: 10,
                            style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
    }

    private func tapDelete() {
        haptic()
        if settings.layout == .t9, !t9Digits.isEmpty {
            t9Digits.removeLast()
        } else if settings.layout == .qwerty,
                  !composition.isEmpty {
            composition.removeLast()
        } else {
            actions.deleteBackward()
            if settings.layout == .english,
               !englishWord.isEmpty {
                englishWord.removeLast()
            }
        }
    }

    // MARK: - 底行：符号 | 123 | 空格（麦克风）| 中/英 | 换行

    private var bottomRow: some View {
        HStack(spacing: 6) {
            grayKey(text: "符号") { openPanel(.numbers) }
                .frame(width: 52)
            Button {
                openPanel(.numbers)
            } label: {
                Text("123")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(KBColor.text)
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .background(KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 10,
                                    style: .continuous))
                    .shadow(color: .black.opacity(0.07),
                            radius: 1, y: 1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KBKeyButtonStyle())
            .frame(width: 52)
            spaceKey
            grayKey(text: settings.layout == .english
                    ? "中" : "中/英") {
                haptic()
                clearComposition()
                settings.layout = settings.layout == .english
                    ? .t9 : .english
            }
            .frame(width: 52)
            grayKey(text: actions.returnLabel) {
                tapReturn()
            }
            .frame(width: 58)
        }
        .frame(height: 54)
    }

    /// 空格键：中间麦克风图标提示；短按空格/选首候选，
    /// 长按（0.35s）开始录音，松手结束并上屏。
    private var spaceKey: some View {
        SpaceKeyView(
            fill: KBColor.keyWhite,
            textColor: KBColor.secondary,
            listening: voice.isListening,
            onTap: { tapSpace() },
            onLongPressStart: { startVoiceFromSpace() },
            onLongPressEnd: { finishVoiceInsert() })
    }

    private func tapSpace() {
        haptic()
        if settings.layout == .t9, !t9Digits.isEmpty {
            pickCandidate(candidates.first ?? t9Digits)
        } else if settings.layout == .qwerty,
                  !composition.isEmpty {
            pickCandidate(candidates.first ?? composition)
        } else {
            actions.insert(" ")
            englishWord = ""
        }
    }

    private func tapReturn() {
        haptic()
        commitFirstCandidate()
        actions.insert("\n")
    }

    private func insertPunctuation(_ s: String) {
        haptic()
        commitFirstCandidate()
        actions.insert(s)
    }

    // MARK: - 语音（长按空格 / 语音面板共用）

    private func startVoiceFromSpace() {
        haptic()
        voice.start(fullAccess: actions.hasFullAccess)
    }

    private func finishVoiceInsert() {
        voice.stop { [self] text in
            let trimmed = text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                actions.insert(trimmed)
                if panel == .voice { panel = nil }
            } else if case .denied = voice.state {
                // 没录成要让用户看到原因，不静默失败。
                panel = .voice
            }
        }
    }

// MARK: - 数字符号

private var numberKeys: some View {
let pages: [[String]] = [
["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
["-", "/", "：", "；", "（", "）", "¥", "＆", "＠", "＂"],
["。", "，", "、", "？", "！", "…", "·", "～", "《", "》"],
]
let symbols = ["", "｛", "｝", "＃", "％",
"＾", "＊", "＋", "＝", "＿", "＼", "｜",
"＜", "＞", "＄", "€", "£", "°", "℃",
"①", "②", "③", "★", "☆", "♥", "✓", "→", "←"]
return VStack(spacing: 6) {
if symbolPage == 0 {
ForEach(pages, id: \.self) { row in
HStack(spacing: 5) {
ForEach(row, id: \.self) { s in
symbolKey(s)
}
}
.frame(maxHeight:.infinity)
}
} else {
ScrollView(showsIndicators: false) {
LazyVGrid(
columns: Array(repeating: GridItem(
.flexible(), spacing: 5), count: 8),
spacing: 5) {
ForEach(symbols, id: \.self) { s in
symbolKey(s)
.frame(height: 44)
}
}
}
.frame(maxHeight:.infinity)
}
HStack(spacing: 6) {
grayKey(text: symbolPage == 0 ? "#+=" : "123") {
symbolPage = symbolPage == 0 ? 1 : 0
}
.frame(width: 52)
grayKey(text: "返回") { closePanel()}
.frame(width: 52)
spaceKey
DeleteKeyView(fill: KBColor.keyGray,
textColor: KBColor.text) {
actions.deleteBackward()
}
.frame(width: 52)
grayKey(text: actions.returnLabel) {
actions.insert("\n")
}
.frame(width: 58)
}
.frame(height: 54)
}
}

private func symbolKey(_ s: String) -> some View {
Button {
haptic()
actions.insert(s)
} label: {
Text(s)
.font(.system(size: 19, design:.rounded))
.foregroundStyle(KBColor.text)
.frame(maxWidth:.infinity,
maxHeight:.infinity)
.background(KBColor.keyWhite,
in: RoundedRectangle(
cornerRadius: 10,
style:.continuous))
.shadow(color:.black.opacity(0.07),
radius: 1, y: 1)
.contentShape(Rectangle())
}
.buttonStyle(KBKeyButtonStyle())
}

// MARK: - 表情

private var emojiPanel: some View {
let categories: [(String, [String])] = [
("常用", ["😀", "😂", "🥰", "😍", "😘", "😎", "🤔",
"😅", "😭", "😡", "👍", "👏", "🙏", "💪",
"❤️", "🔥", "🎉", "✨", "🌹", "🍻", "☕",
"🚀", "💯", "🆗", "👌", "🤝", "🫡", "🥳"]),
("脸", ["😀", "😁", "😆", "🤣", "😊", "😇", "🙂",
"🙃", "😉", "😌", "😴", "🤤", "😷", "🤒",
"🥵", "🥶", "😱", "😳", "🥺", "😤", "🤯",
"🥴", "😵", "🤠", "🥸", "😈", "💀", "👻"]),
("手势", ["👍", "👎", "👏", "🙌", "👐", "🤲", "🙏",
"✌️", "🤞", "🤟", "🤘", "👌", "🤌", "🤏",
"👈", "👉", "👆", "👇", "☝️", "✋", "🤚",
"🖐️", "🖖", "👋", "🤙", "💪", "🦾", "🖕"]),
("物品", ["📱", "💻", "⌚", "🎧", "📷", "🔋", "💡",
"💰", "💳", "🧾", "📦", "🎁", "🛒", "🏠",
"🚗", "✈️", "🚄", "☀️", "🌙", "⭐", "🌈",
"❄️", "🌧️", "🍎", "🍔", "🍺", "🎂", "⚽"]),
]
return VStack(spacing: 6) {
HStack(spacing: 6) {
ForEach(categories.indices, id: \.self) { i in
Button(categories[i].0) { emojiCategory = i}
.font(.footnote.weight(.semibold))
.foregroundStyle(emojiCategory == i
? Color.white: KBColor.text)
.padding(.horizontal, 12)
.padding(.vertical, 6)
.background(emojiCategory == i
? KBColor.accent: KBColor.keyWhite,
in: Capsule())
.buttonStyle(.plain)
}
Spacer()
Button {
actions.deleteBackward()
} label: {
Image(systemName: "delete.left")
.foregroundStyle(KBColor.text)
.frame(width: 42, height: 30)
.background(KBColor.keyGray, in: Capsule())
.contentShape(Capsule())
}
.buttonStyle(.plain)
.accessibilityLabel("删除")
}
ScrollView(showsIndicators: false) {
LazyVGrid(
columns: Array(repeating: GridItem(
.flexible(), spacing: 4), count: 8),
spacing: 4) {
ForEach(categories[emojiCategory].1,
id: \.self) { e in
Button {
haptic()
actions.insert(e)
} label: {
Text(e)
.font(.system(size: 27))
.frame(maxWidth:.infinity)
.frame(height: 42)
.contentShape(Rectangle())
}
.buttonStyle(KBKeyButtonStyle())
}
}
}
}
}

// MARK: - 剪贴板（需完全访问，最近 20 条）

private var clipboardPanel: some View {
Group {
if !actions.hasFullAccess {
panelNotice(
icon: "lock.fill",
title: "剪贴板需要「允许完全访问」",
body: "系统设置 → 通用 → 键盘 → 键盘 → YANG键盘 → 打开「允许完全访问」。打字不需要完全访问；剪贴内容只存在本机，不上传。")
} else if clipItems.isEmpty {
panelNotice(
icon: "doc.on.clipboard",
title: "剪贴板是空的",
body: "复制一段文字后回到这里，点按即可上屏；最近复制过的会留在这里。")
} else {
VStack(spacing: 6) {
panelHeader("剪贴板")
ScrollView(showsIndicators: false) {
LazyVStack(spacing: 6) {
ForEach(clipItems, id: \.self) { item in
HStack(spacing: 8) {
Button {
haptic()
actions.insert(item)
} label: {
Text(item)
.font(.subheadline)
.foregroundStyle(
KBColor.text)
.lineLimit(2)
.multilineTextAlignment(
.leading)
.frame(
maxWidth:.infinity,
alignment:.leading)
.contentShape(
Rectangle())
}
.buttonStyle(.plain)
Button {
addPhrase(item)
} label: {
Image(systemName:
"text.badge.plus")
.foregroundStyle(
KBColor.accent)
}
.buttonStyle(.plain)
.accessibilityLabel("存为常用语")
Button {
removeClip(item)
} label: {
Image(systemName: "trash")
.foregroundStyle(
KBColor.secondary)
}
.buttonStyle(.plain)
.accessibilityLabel("删除这条")
}
.padding(.horizontal, 12)
.padding(.vertical, 9)
.background(
KBColor.keyWhite,
in: RoundedRectangle(
cornerRadius: 14,
style:.continuous))
}
}
.padding(.vertical, 2)
}
}
}
}
.onAppear { loadClipboard()}
}

private func loadClipboard() {
guard actions.hasFullAccess else { return}
let defaults = KBSettings.sharedDefaults()
var history = defaults.stringArray(
forKey: "yang-kb-clip-history") ?? []
if let current = UIPasteboard.general.string?
.trimmingCharacters(in:.whitespacesAndNewlines),
!current.isEmpty {
history.removeAll { $0 == current}
history.insert(current, at: 0)
history = Array(history.prefix(20))
defaults.set(history, forKey: "yang-kb-clip-history")
}
clipItems = history
}

private func removeClip(_ item: String) {
clipItems.removeAll { $0 == item}
KBSettings.sharedDefaults().set(
clipItems, forKey: "yang-kb-clip-history")
}

// MARK: - 常用语

private var phrasesPanel: some View {
let presets: [(String, [String])] = [
("门店", [
"您好，这款现在有优惠，我给您算一下到手价。",
"有现货，今天就能拿走。",
"国补需要身份证和云闪付，我帮您操作。",
"分期免息，首付很低。",
"以旧换新还能再抵一部分。",
"我加您微信，把参数和报价发您。",
"稍等，我帮您查一下库存。",
"这款续航和快充都很强，日常用足够了。",
]),
("日常", [
"好的，收到。", "马上到。", "稍等一下。",
"没问题，包在我身上。", "谢谢！", "辛苦了。",
"路上注意安全。", "到家跟我说一声。",
]),
]
return VStack(spacing: 6) {
panelHeader("常用语")
ScrollView(showsIndicators: false) {
LazyVStack(alignment:.leading, spacing: 8) {
if !customPhrases.isEmpty {
phraseSectionTitle("我的常用语")
ForEach(customPhrases, id: \.self) { p in
HStack(spacing: 8) {
phraseButton(p)
Button {
removePhrase(p)
} label: {
Image(systemName: "trash")
.foregroundStyle(
KBColor.secondary)
}
.buttonStyle(.plain)
.accessibilityLabel("删除常用语")
}
}
}
ForEach(presets, id: \.0) { section in
phraseSectionTitle(section.0)
ForEach(section.1, id: \.self) { p in
phraseButton(p)
}
}
Text("小提示：在剪贴板面板点「存为常用语」可添加自己的话术。")
.font(.footnote)
.foregroundStyle(KBColor.secondary)
.padding(.top, 2)
}
.padding(.vertical, 2)
}
}
}

private func phraseSectionTitle(_ title: String) -> some View {
Text(title)
.font(.footnote.weight(.semibold))
.foregroundStyle(KBColor.secondary)
.padding(.leading, 4)
}

private func phraseButton(_ p: String) -> some View {
Button {
haptic()
actions.insert(p)
} label: {
Text(p)
.font(.subheadline)
.foregroundStyle(KBColor.text)
.multilineTextAlignment(.leading)
.frame(maxWidth:.infinity, alignment:.leading)
.padding(.horizontal, 12)
.padding(.vertical, 9)
.background(KBColor.keyWhite,
in: RoundedRectangle(
cornerRadius: 14,
style:.continuous))
.contentShape(Rectangle())
}
.buttonStyle(.plain)
}

private func loadCustomPhrases() {
customPhrases = KBSettings.sharedDefaults()
.stringArray(forKey: "yang-kb-phrases") ?? []
}

private func addPhrase(_ p: String) {
guard !customPhrases.contains(p) else { return}
customPhrases.insert(p, at: 0)
customPhrases = Array(customPhrases.prefix(50))
KBSettings.sharedDefaults().set(
customPhrases, forKey: "yang-kb-phrases")
}

private func removePhrase(_ p: String) {
customPhrases.removeAll { $0 == p}
KBSettings.sharedDefaults().set(
customPhrases, forKey: "yang-kb-phrases")
}

    // MARK: - 手写找字（笔画数 / 拼音查找）
    // 如实说明：不是手写识别引擎——在画布上写，
    // 按落笔次数（笔画数）给候选字；也可敲拼音查找。

    private var handwritingPanel: some View {
        let strokeCount = strokes.count
            + (currentStroke.isEmpty ? 0 : 1)
        let byStroke: [String] = {
            guard strokeCount > 0 else { return [] }
            var out: [String] = []
            for n in [strokeCount, strokeCount - 1,
                      strokeCount + 1] where n >= 1 {
                if let chars = PinyinLexicon.byStrokeCount[n] {
                    out += chars.map { String($0) }
                }
            }
            return out
        }()
        let byPinyin = lookupPinyin.isEmpty
            ? [] : PinyinLexicon.candidates(for: lookupPinyin)
        return HStack(spacing: 8) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16,
                                     style: .continuous)
                        .fill(KBColor.keyWhite)
                    GeometryReader { geo in
                        Path { path in
                            path.move(to: CGPoint(
                                x: geo.size.width / 2, y: 6))
                            path.addLine(to: CGPoint(
                                x: geo.size.width / 2,
                                y: geo.size.height - 6))
                            path.move(to: CGPoint(
                                x: 6, y: geo.size.height / 2))
                            path.addLine(to: CGPoint(
                                x: geo.size.width - 6,
                                y: geo.size.height / 2))
                        }
                        .stroke(KBColor.keyGray, lineWidth: 1)
                    }
                    Canvas { ctx, _ in
                        for stroke in strokes + [currentStroke]
                        where stroke.count > 1 {
                            var path = Path()
                            path.move(to: stroke[0])
                            for point in stroke.dropFirst() {
                                path.addLine(to: point)
                            }
                            ctx.stroke(
                                path,
                                with: .color(KBColor.accent),
                                style: StrokeStyle(
                                    lineWidth: 4,
                                    lineCap: .round,
                                    lineJoin: .round))
                        }
                    }
                    if strokes.isEmpty && currentStroke.isEmpty {
                        Text("在这里写字\n按笔画数找字")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(KBColor.secondary)
                    }
                }
                .frame(width: 128)
                .frame(maxHeight: .infinity)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        currentStroke.append(value.location)
                    }
                    .onEnded { _ in
                        if currentStroke.count > 1 {
                            strokes.append(currentStroke)
                        }
                        currentStroke = []
                    })
                HStack(spacing: 6) {
                    smallPanelButton("撤销") {
                        if !strokes.isEmpty {
                            strokes.removeLast()
                        }
                    }
                    smallPanelButton("清除") {
                        strokes = []
                        currentStroke = []
                        lookupPinyin = ""
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(strokeCount > 0
                         ? "\(strokeCount) 画" : "笔画候选")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(KBColor.secondary)
                    if !lookupPinyin.isEmpty {
                        Text(lookupPinyin)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(KBColor.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(KBColor.keyWhite,
                                        in: Capsule())
                        Button("清除拼音") { lookupPinyin = "" }
                            .font(.footnote)
                            .foregroundStyle(KBColor.accent)
                    }
                }
                ScrollView(showsIndicators: false) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(
                            .flexible(), spacing: 4), count: 6),
                        spacing: 4) {
                        ForEach(byPinyin + byStroke,
                                id: \.self) { ch in
                            Button {
                                haptic()
                                actions.insert(ch)
                                strokes = []
                                lookupPinyin = ""
                            } label: {
                                Text(ch)
                                    .font(.system(size: 21))
                                    .foregroundStyle(KBColor.text)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(
                                        KBColor.keyWhite,
                                        in: RoundedRectangle(
                                            cornerRadius: 10,
                                            style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(KBKeyButtonStyle())
                        }
                    }
                }
                VStack(spacing: 4) {
                    ForEach(["qwertyuiop", "asdfghjklzxcvbnm"],
                            id: \.self) { row in
                        HStack(spacing: 3) {
                            ForEach(Array(row), id: \.self) { ch in
                                Button {
                                    lookupPinyin.append(ch)
                                } label: {
                                    Text(String(ch))
                                        .font(.system(
                                            size: 13,
                                            design: .rounded))
                                        .foregroundStyle(
                                            KBColor.text)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 26)
                                        .background(
                                            KBColor.keyGray,
                                            in: RoundedRectangle(
                                                cornerRadius: 7,
                                                style: .continuous))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(KBKeyButtonStyle())
                            }
                        }
                    }
                }
            }
        }
    }

    private func smallPanelButton(
        _ title: String,
        action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(KBColor.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(KBColor.keyWhite, in: Capsule())
            .buttonStyle(.plain)
    }

    // MARK: - 语音面板
    // 点麦克风开始、点停止自动上屏；也可长按空格录音
    // 松手上屏。离线推理引擎未接入时走系统语音兜底，
    // 如实标注，不假装离线识别。

    private var voicePanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                Button {
                    if voice.isListening {
                        finishVoiceInsert()
                    } else {
                        voice.start(
                            fullAccess: actions.hasFullAccess)
                    }
                } label: {
                    Image(systemName: voice.isListening
                          ? "stop.fill" : "mic.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(
                            voice.isListening
                                ? Color.red : KBColor.accent,
                            in: Circle())
                        .shadow(color: KBColor.accent.opacity(0.35),
                                radius: 10, y: 4)
                        .contentShape(Circle())
                }
                .buttonStyle(KBKeyButtonStyle())
                .accessibilityLabel(voice.isListening
                                    ? "停止并上屏" : "开始语音")
                Text(voice.isListening
                     ? "正在听…说完点停止，自动上屏"
                     : "点麦克风说话，或回键盘长按空格录音")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(voice.isListening
                                     ? Color.red
                                     : KBColor.secondary)
                if !voice.transcript.isEmpty {
                    Text(voice.transcript)
                        .font(.body)
                        .foregroundStyle(KBColor.text)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(KBColor.keyWhite,
                                    in: RoundedRectangle(
                                        cornerRadius: 14,
                                        style: .continuous))
                }
                if case .denied(let reason) = voice.state {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(Color.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                HStack(spacing: 8) {
                    smallPanelButton("打开 YANG 授权/下载模型") {
                        actions.openURL("yang://keyboard")
                    }
                    smallPanelButton("切系统键盘听写") {
                        actions.nextKeyboard()
                    }
                }
                Text(voiceModels.engineDescription)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KBColor.accent)
                    .multilineTextAlignment(.center)
                Text("离线模型在 YANG 设置 → YANG 键盘按需下载（SenseVoice 约230MB / Zipformer 约27MB）。键盘语音需完全访问 + YANG 已获麦克风/语音授权。")
                    .font(.caption2)
                    .foregroundStyle(KBColor.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .onAppear { voiceModels.refresh() }
    }

    // MARK: - 键盘设置（布局 / 高度 / 单手 / 悬浮）

    private var settingsPanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                panelHeader("键盘设置")
                VStack(alignment: .leading, spacing: 6) {
                    Text("键盘布局")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KBColor.text)
                    Picker("键盘布局",
                           selection: $settings.layout) {
                        ForEach(KBLayout.allCases, id: \.self) {
                            Text($0.label).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Button {
                    openPanel(.customize)
                } label: {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                        Text("定制工具栏")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                    }
                    .foregroundStyle(KBColor.text)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 14,
                                    style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("键盘高度")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KBColor.text)
                        Spacer()
                        Text("\(Int(settings.height))")
                            .font(.footnote)
                            .foregroundStyle(KBColor.secondary)
                    }
                    Slider(value: Binding(
                        get: { settings.height },
                        set: { value in
                            settings.height = value
                            actions.setHeight(value)
                        }), in: 258...386, step: 4)
                        .tint(KBColor.accent)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("单手模式")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KBColor.text)
                    Picker("单手模式", selection: $settings.oneHand) {
                        ForEach(KBOneHand.allCases, id: \.self) {
                            Text($0.label).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("悬浮样式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KBColor.text)
                        Text("紧凑圆角卡（系统不允许真悬浮拖动）")
                            .font(.caption)
                            .foregroundStyle(KBColor.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $settings.floating)
                        .labelsHidden()
                        .tint(KBColor.accent)
                }
                HStack(spacing: 6) {
                    Image(systemName: actions.hasFullAccess
                          ? "checkmark.circle.fill" : "lock.fill")
                        .foregroundStyle(actions.hasFullAccess
                            ? KBColor.accent : KBColor.secondary)
                    Text(actions.hasFullAccess
                         ? "完全访问已开启：剪贴板、震动、语音可用"
                         : "完全访问未开启：打字正常，剪贴板/语音需去系统设置开启")
                        .font(.footnote)
                        .foregroundStyle(KBColor.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private func panelNotice(icon: String, title: String,
                             body: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(KBColor.secondary)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.text)
            Text(body)
                .font(.footnote)
                .foregroundStyle(KBColor.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("返回键盘") { closePanel() }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KBColor.accent)
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 键帽按压反馈：只变暗，不缩放（缩放会让命中区域
/// 在扩展里漂移，是「点了没反应」的嫌疑之一）。
struct KBKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.06),
                       value: configuration.isPressed)
    }
}

/// 删除键：按下立即删一字，长按连删，松手即停。
/// 用 DragGesture(minimumDistance: 0) 拿按下/松开，
/// 不用 tap+longPress 组合手势（会互相延迟/吞点击）。
struct DeleteKeyView: View {
    var fill: Color
    var textColor: Color
    var onDelete: () -> Void

    @State private var timer: Timer?
    @State private var pressing = false

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(
                cornerRadius: 10, style: .continuous))
            .opacity(pressing ? 0.55 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressing else { return }
                    pressing = true
                    onDelete()
                    timer?.invalidate()
                    timer = Timer.scheduledTimer(
                        withTimeInterval: 0.45,
                        repeats: false) { _ in
                        timer = Timer.scheduledTimer(
                            withTimeInterval: 0.09,
                            repeats: true) { _ in onDelete() }
                    }
                }
                .onEnded { _ in
                    pressing = false
                    timer?.invalidate()
                    timer = nil
                })
            .accessibilityLabel("删除")
            .accessibilityAddTraits(.isButton)
    }
}

/// 空格键（微信式）：中间麦克风图标；短按 = 空格/
/// 选首候选，长按 0.35s 开始录音，松手结束上屏。
/// DragGesture(minimumDistance: 0) 区分短/长按，
/// 录音中键面变红提示。
struct SpaceKeyView: View {
    var fill: Color
    var textColor: Color
    var listening: Bool
    var onTap: () -> Void
    var onLongPressStart: () -> Void
    var onLongPressEnd: () -> Void

    @State private var timer: Timer?
    @State private var pressing = false
    @State private var longPressed = false

    var body: some View {
        ZStack {
            Text("空格")
                .font(.system(size: 14))
                .foregroundStyle(listening ? Color.white
                                 : textColor)
                .offset(x: -22)
            Image(systemName: listening
                  ? "waveform" : "mic.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(listening ? Color.white
                                 : textColor)
                .offset(x: 26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(listening ? Color.red : fill,
                    in: RoundedRectangle(
                        cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
        .opacity(pressing && !longPressed ? 0.6 : 1)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !pressing else { return }
                pressing = true
                longPressed = false
                timer?.invalidate()
                timer = Timer.scheduledTimer(
                    withTimeInterval: 0.35,
                    repeats: false) { _ in
                    longPressed = true
                    onLongPressStart()
                }
            }
            .onEnded { _ in
                timer?.invalidate()
                timer = nil
                pressing = false
                if longPressed {
                    longPressed = false
                    onLongPressEnd()
                } else {
                    onTap()
                }
            })
        .accessibilityLabel("空格，长按语音输入")
        .accessibilityAddTraits(.isButton)
    }
}
