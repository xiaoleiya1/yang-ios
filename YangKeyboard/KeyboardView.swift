import SwiftUI
import UIKit
import WebKit

/// YANG 键盘主界面（6.3 输入法完全重构）：
/// 浅灰底 + 白键（圆角 10、轻阴影）+ 灰功能键，
/// 深色模式适配；默认九宫格（T9），可切 26 键拼音 /
/// 英文 26 键（键盘选择面板，持久化）。
/// 工具栏默认只放少数白色圆形图标按钮（左上展开 +
/// Y 标识 + 语音/表情/剪贴板 + 右侧收起），可在
/// 「定制工具栏」里勾选增减，持久化到 App Group。
/// 左上按钮展开 4×2 大卡功能面板，再点收回键盘。
///
/// 输入上屏链路（6.3 新引擎 ImeEngine）：
/// - DP 切分整句候选置首，候选带 consumed：选
///   候选只消耗一段，剩余组字继续出候选，连续
///   打长句永不无候选；组字串显示切分 ni'hao'ma。
/// - 顶栏同高 morph：工具栏/候选栏/语音条同为
///   44 高互相淡入滑动，不跳版；候选可横滑，右
///   侧箭头展开候选网格；首选高亮。
/// - 按键按下缩放+变色 spring，26 键气泡预览、
///   上滑/长按出数字符号，空格左右滑移光标，
///   删除长按连删加速，面板切换滑动淡入。
/// - 语音：WebView getUserMedia 采集 PCM 喂系统
///   识别（原生录音在扩展被系统禁），失败明确
///   报错并可跳主 App yang://voice 兜底，回来
///   打开键盘自动上屏 pending。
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
    case candidates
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
    var moveCursor: (Int) -> Void
    var consumePendingVoice: () -> String?
    var contextBefore: () -> String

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
    /// T9 拼音筛选（首段音节），改数字/选词时清除。
    @State private var t9Filter: String?
    /// 键盘每次出现 +1，强制刷新回车文案等现读状态。
    @State private var refreshTick = 0
    @State private var featurePage = 0
    @State private var featureDrag: CGFloat = 0
    @State private var lastCommitted = ""
    @State private var showAssociations = false
    @State private var voiceReview: String?
    @State private var voiceOriginal = ""
    @State private var voiceUseCorrected = true
    @State private var voicePunctuation = true
    @State private var voiceReplacements: [(String, String)] = []
    @State private var lastVoiceDiagAt = Date.distantPast
    @State private var lastHapticAt = Date.distantPast

    private var composing: Bool {
        panel == nil && (!composition.isEmpty
            || !t9Digits.isEmpty || !englishWord.isEmpty)
    }

    /// 引擎结果：候选（带 consumed）+ 切分显示 +
    /// T9 拼音筛选选项。组字串再长也有候选。
    private var imeResult: ImeResult {
        switch settings.layout {
        case .english:
            return ImeResult(candidates:
                ImeEngine.shared.englishCandidates(
                    for: englishWord))
        case .qwerty:
            return ImeEngine.shared
                .pinyinCandidates(for: composition)
        case .t9:
            return ImeEngine.shared.t9Candidates(
                for: t9Digits, syllableFilter: t9Filter)
        }
    }

    private var candidates: [ImeCandidate] {
        imeResult.candidates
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
                    topBar
                    panelView
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                        .transition(.opacity.combined(
                            with: .move(edge: .bottom)))
                        .id(panelID)
                }
                .animation(.spring(response: 0.32,
                                   dampingFraction: 0.86),
                           value: panelID)
                .padding(.horizontal, settings.floating ? 10 : 6)
                .padding(.vertical, settings.floating ? 8 : 5)
                .frame(width: contentW,
                       height: CGFloat(settings.height))
                .background(KBColor.background)
                .clipShape(RoundedRectangle(
                    cornerRadius: settings.floating ? 24 : 0,
                    style: .continuous))
                .padding(.horizontal, settings.floating ? 8 : 0)
                // 语音采集隐藏 WebView：挂在层级里
                // getUserMedia 才可能工作，2×2 近透明、
                // 不接点击。
                VoiceWebView(webView: voice.webView)
                    .frame(width: 2, height: 2)
                    .opacity(0.01)
                    .allowsHitTesting(false)
            }
            .frame(width: totalW,
                   height: CGFloat(settings.height))
        }
        .frame(height: CGFloat(settings.height))
        .onAppear {
            loadCustomPhrases()
            consumePendingVoice()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .yangKeyboardWillAppear)) { _ in
            refreshTick += 1
            consumePendingVoice()
        }
        .onChange(of: composing) { isComposing in
            if !isComposing, panel == .candidates {
                panel = nil
            }
        }
        .onChange(of: composition) { _ in
            if candidates.contains(where: {
                $0.kind == .correction }) {
                KBDiag.bump("correctionShown")
            }
            if !composition.isEmpty {
                showAssociations = false
            }
        }
        .onChange(of: voice.transcript) { text in
            let now = Date()
            if !text.isEmpty,
               now.timeIntervalSince(lastVoiceDiagAt) > 0.6 {
                lastVoiceDiagAt = now
                KBDiag.bump("voicePartial")
            }
        }
        .onDisappear { voice.cancel() }
    }

    private var panelID: String {
        switch panel {
        case .none: return "keys-\(settings.layout.rawValue)"
        case .feature: return "feature"
        case .emoji: return "emoji"
        case .clipboard: return "clipboard"
        case .phrases: return "phrases"
        case .handwriting: return "handwriting"
        case .voice: return "voice"
        case .settings: return "settings"
        case .keyboardSelect: return "keyboardSelect"
        case .customize: return "customize"
        case .numbers: return "numbers"
        case .candidates: return "candidates"
        }
    }

    /// 顶栏同高 morph（44）：组字时候选栏、录音时
    /// 语音条、平时工具栏，互相淡入滑动不跳版。
    private var topBar: some View {
        ZStack {
            if voice.isListening {
                listeningBar
                    .transition(.opacity.combined(
                        with: .offset(y: 6)))
            } else if showAssociations, panel == nil,
                      !associations.isEmpty {
                associationBar
                    .transition(.opacity.combined(
                        with: .offset(y: 6)))
            } else if composing || panel == .candidates {
                candidateBar
                    .transition(.opacity.combined(
                        with: .offset(y: 6)))
            } else {
                toolbar
                    .transition(.opacity.combined(
                        with: .offset(y: -6)))
            }
        }
        .frame(height: 44)
        .animation(.spring(response: 0.3,
                           dampingFraction: 0.85),
                   value: voice.isListening)
        .animation(.spring(response: 0.3,
                           dampingFraction: 0.85),
                   value: composing)
        .animation(.spring(response: 0.3,
                           dampingFraction: 0.85),
                   value: panel == .candidates)
    }

    /// 主 App 语音兜底的 pending 文本：键盘出现时
    /// 自动插入并清除（控制器侧查完全访问）。
    private func consumePendingVoice() {
        if let text = actions.consumePendingVoice(),
           !text.isEmpty {
            actions.insert(text)
            haptic()
        }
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
        .frame(height: 44)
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
        voiceReview = nil
        panel = nil
    }

    private func openPanel(_ target: KBPanel) {
        if panel == .voice && target != .voice { voice.cancel() }
        panel = target
        if target == .clipboard { loadClipboard() }
    }

    private var associations: [String] {
        let context = lastCommitted.isEmpty
            ? actions.contextBefore() : lastCommitted
        return ImeEngine.shared
            .nextWordAssociations(context: context)
    }

    /// 无组字时上下文联想：点词上屏并继续联想。
    private var associationBar: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(associations, id: \.self) { word in
                        Button {
                            haptic()
                            KBDiag.bump("associationTap")
                            actions.insert(word)
                            lastCommitted = word
                            if associations.isEmpty {
                                showAssociations = false
                            }
                        } label: {
                            Text(word)
                                .font(.body)
                                .foregroundStyle(KBColor.text)
                                .lineLimit(1)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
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
                .padding(.vertical, 2)
            }
            circleButton(symbol: "xmark", label: "关闭联想") {
                showAssociations = false
            }
        }
        .frame(height: 44)
    }

    // MARK: - 候选栏 / 语音条

    private var candidateBar: some View {
        let result = imeResult
        return HStack(spacing: 6) {
            // 组字串切分显示（ni'hao'ma / T9 拼音切分），
            // 点它上屏组字串本身。
            Button {
                haptic()
                if settings.layout == .english {
                    englishWord = ""
                    actions.insert(" ")
                } else if let raw = result.candidates
                    .last(where: { $0.kind == .raw }) {
                    pickCandidate(raw)
                }
            } label: {
                Text(settings.layout == .english
                     ? englishWord
                     : result.segmented.isEmpty
                         ? (settings.layout == .t9
                            ? t9Digits : composition)
                         : result.segmented)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KBColor.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(KBColor.keyWhite, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(KBKeyButtonStyle())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    // T9 拼音筛选 chips（首段音节）。
                    if settings.layout == .t9,
                       result.syllableOptions.count > 1 {
                        ForEach(result.syllableOptions,
                                id: \.self) { option in
                            Button {
                                haptic()
                                t9Filter =
                                    t9Filter == option
                                    ? nil : option
                            } label: {
                                Text(option)
                                    .font(.footnote
                                        .weight(.semibold))
                                    .foregroundStyle(
                                        t9Filter == option
                                        ? Color.white
                                        : KBColor.secondary)
                                    .padding(.horizontal, 9)
                                    .frame(height: 28)
                                    .background(
                                        t9Filter == option
                                        ? KBColor.accent
                                        : KBColor.keyGray
                                            .opacity(0.55),
                                        in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(KBKeyButtonStyle())
                        }
                        Divider().frame(height: 22)
                    }
                    ForEach(Array(result.candidates
                        .enumerated()), id: \.element.id) {
                        item in
                        candidateChip(item.element,
                                      first: item.offset == 0)
                    }
                }
                .padding(.vertical, 2)
                .animation(.spring(response: 0.28,
                                   dampingFraction: 0.85),
                           value: result.candidates
                               .map(\.id).joined())
            }
            // 展开候选网格 / 收回。
            circleButton(
                symbol: panel == .candidates
                    ? "chevron.up" : "chevron.down",
                label: panel == .candidates
                    ? "收回候选" : "展开全部候选") {
                togglePanel(.candidates)
            }
        }
        .frame(height: 44)
    }

    private func candidateChip(_ cand: ImeCandidate,
                               first: Bool) -> some View {
        Button {
            pickCandidate(cand)
        } label: {
            HStack(spacing: 4) {
                Text(cand.text)
                if cand.kind == .correction {
                    Text("改")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(KBColor.accent)
                }
            }
                .font(.body.weight(first ? .semibold : .regular))
                .foregroundStyle(first ? Color.white
                                 : KBColor.text)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .background(
                    first ? KBColor.accent : KBColor.keyWhite,
                    in: RoundedRectangle(cornerRadius: 10,
                                         style: .continuous))
                .shadow(color: .black.opacity(0.05),
                        radius: 1, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
        .transition(.scale(scale: 0.85)
            .combined(with: .opacity))
    }

    /// 候选网格面板：全部候选平铺，选一段后剩余
    /// 组字继续出候选并留在网格里，选完自动收回。
    private var candidateGridPanel: some View {
        VStack(spacing: 6) {
            panelHeader("全部候选")
            ScrollView(showsIndicators: false) {
                LazyVGrid(
                    columns: [GridItem(
                        .adaptive(minimum: 64), spacing: 6)],
                    spacing: 6) {
                    ForEach(Array(candidates.enumerated()),
                            id: \.element.id) { item in
                        Button {
                            pickCandidate(item.element)
                        } label: {
                            Text(item.element.text)
                                .font(.body.weight(
                                    item.offset == 0
                                    ? .semibold : .regular))
                                .foregroundStyle(
                                    item.offset == 0
                                    ? Color.white : KBColor.text)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    item.offset == 0
                                    ? KBColor.accent
                                    : KBColor.keyWhite,
                                    in: RoundedRectangle(
                                        cornerRadius: 10,
                                        style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KBKeyButtonStyle())
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// 长按空格/语音面板录音时顶栏 morph 成语音条：
    /// 波形 + 实时文字 + 停止上屏（松手也会上屏）。
    private var listeningBar: some View {
        HStack(spacing: 9) {
            Circle().fill(Color.red)
                .frame(width: 9, height: 9)
                .scaleEffect(1 + voice.level * 0.7)
                .animation(.easeOut(duration: 0.08),
                           value: voice.level)
            waveformBars(height: 26)
            Text(voice.transcript.isEmpty
                 ? (voice.state == .starting
                    ? "启动中…" : "正在听…")
                 : voice.transcript)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.text)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("上屏") { finishVoiceInsert() }
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(KBColor.accent, in: Capsule())
                .buttonStyle(KBKeyButtonStyle())
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(KBColor.keyWhite,
                    in: RoundedRectangle(cornerRadius: 12,
                                         style: .continuous))
    }

    private func waveformBars(height: CGFloat) -> some View {
        HStack(spacing: 2.5) {
            ForEach(Array(voice.levels.suffix(14).enumerated()),
                    id: \.offset) { item in
                Capsule()
                    .fill(KBColor.accent)
                    .frame(width: 3,
                           height: max(3, item.element * height))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.08),
                   value: voice.levels)
    }

    /// 选候选：只消耗 consumed 段，剩余组字保留
    /// 继续出候选；同时学习调频。
    private func pickCandidate(_ cand: ImeCandidate) {
        haptic()
        if cand.kind == .correction {
            KBDiag.bump("correctionPicked")
        }
        switch settings.layout {
        case .english:
            for _ in englishWord { actions.deleteBackward() }
            actions.insert(cand.text + " ")
            englishWord = ""
        case .qwerty:
            actions.insert(cand.text)
            ImeEngine.shared.learn(code: cand.code,
                                   text: cand.text)
            composition = String(
                composition.dropFirst(
                    min(cand.consumed, composition.count)))
        case .t9:
            actions.insert(cand.text)
            ImeEngine.shared.learn(code: cand.code,
                                   text: cand.text)
            t9Digits = String(
                t9Digits.dropFirst(
                    min(cand.consumed, t9Digits.count)))
            t9Filter = nil
        }
        if settings.layout != .english {
            lastCommitted = cand.text
            showAssociations = true
        }
        // 候选网格里选完最后一段自动收回键盘。
        if panel == .candidates, !composing {
            panel = nil
        }
    }

    private func haptic() {
        guard actions.hasFullAccess else { return }
        // 连删等高频调用节流，避免震动叠成一片。
        let now = Date()
        guard now.timeIntervalSince(lastHapticAt) > 0.045
        else { return }
        lastHapticAt = now
        UIImpactFeedbackGenerator(style: .light)
            .impactOccurred()
    }

    private func clearComposition() {
        composition = ""
        t9Digits = ""
        englishWord = ""
        t9Filter = nil
    }

    /// 组字未上屏时先上屏整句首选（标点/换行前调用）。
    private func commitFirstCandidate() {
        if settings.layout == .qwerty, !composition.isEmpty {
            if let first = candidates.first {
                pickCandidate(first)
                // 首选只消耗一段时，剩余继续上屏首选，
                // 直到组字清空（长句标点前整句上屏）。
                while !composition.isEmpty,
                      let next = candidates.first {
                    pickCandidate(next)
                }
            } else {
                actions.insert(composition)
                composition = ""
            }
        } else if settings.layout == .t9, !t9Digits.isEmpty {
            // 首选若是数字串兜底，标点前不上屏数字。
            if let first = candidates.first,
               first.kind != .raw {
                pickCandidate(first)
                while !t9Digits.isEmpty,
                      let next = candidates.first,
                      next.kind != .raw {
                    pickCandidate(next)
                }
            }
            t9Digits = ""
            t9Filter = nil
        }
        englishWord = ""
    }

    // MARK: - 面板分发

    @ViewBuilder
    private var panelView: some View {
        if voice.isListening || voiceReview != nil {
            voiceLivePanel
        } else {
        switch panel {
        case .none:
            keyboardKeys
        case .candidates: candidateGridPanel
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
        // 两页 4x2：左右滑 / 点页点 / 点边缘箭头翻页。
        // 旧版只有一页 + 静态页点，所以滑不动。
        let pages: [[(String, String, String)]] = [
            [("mic.fill", "语音", "voice"),
             ("face.smiling", "表情", "emoji"),
             ("keyboard", "键盘", "keyboardSelect"),
             ("slider.horizontal.3", "工具栏", "customize"),
             ("doc.on.clipboard", "剪贴板", "clipboard"),
             ("text.bubble", "常用语", "phrases"),
             ("pencil.and.scribble", "手写", "handwriting"),
             ("house.fill", "主页", "home")],
            [("display", "远程", "remote"),
             ("externaldrive.fill", "网盘", "drive"),
             ("storefront.fill", "荣耀", "honor"),
             ("yensign.circle.fill", "记账", "accounting"),
             ("slider.horizontal.3", "设置", "settings"),
             ("number", "符号", "numbers"),
             ("keyboard", "键盘", "keyboardSelect"),
             ("house.fill", "主页", "home")],
        ]
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                circleButton(symbol: "chevron.up",
                             label: "收回键盘") {
                    closePanel()
                }
                Spacer()
                circleButton(symbol: "chevron.left",
                             label: "上一页") {
                    setFeaturePage(0)
                }
                circleButton(symbol: "chevron.right",
                             label: "下一页") {
                    setFeaturePage(1)
                }
            }
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(pages.indices, id: \.self) { page in
                        LazyVGrid(
                            columns: Array(repeating: GridItem(
                                .flexible(), spacing: 8),
                                count: 4),
                            spacing: 8) {
                            ForEach(Array(pages[page]
                                .enumerated()),
                                    id: \.offset) { entry in
                                featureCard(entry.element.0,
                                            entry.element.1) {
                                    runFeature(entry.element.2)
                                }
                            }
                        }
                        .frame(width: geo.size.width)
                    }
                }
                .offset(x: -CGFloat(featurePage)
                        * geo.size.width
                        + max(-60, min(60, featureDrag)))
                .animation(.spring(response: 0.32,
                                   dampingFraction: 0.86),
                           value: featurePage)
            }
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        if abs(value.translation.width)
                            > abs(value.translation.height) {
                            featureDrag = value.translation.width
                        }
                    }
                    .onEnded { value in
                        featureDrag = 0
                        if value.translation.width < -40 {
                            setFeaturePage(1)
                        } else if value.translation.width > 40 {
                            setFeaturePage(0)
                        }
                    })
            HStack(spacing: 8) {
                ForEach(0..<2, id: \.self) { page in
                    Button {
                        setFeaturePage(page)
                    } label: {
                        Circle()
                            .fill(featurePage == page
                                  ? KBColor.secondary
                                  : KBColor.keyGray)
                            .frame(width: 8, height: 8)
                            .frame(width: 28, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第\(page + 1)页")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func setFeaturePage(_ page: Int) {
        let target = max(0, min(1, page))
        if target != featurePage {
            featurePage = target
            KBDiag.bump("panelPage")
            haptic()
        }
    }

    private func runFeature(_ id: String) {
        switch id {
        case "voice": openPanel(.voice)
        case "emoji": openPanel(.emoji)
        case "keyboardSelect": openPanel(.keyboardSelect)
        case "customize": openPanel(.customize)
        case "clipboard": openPanel(.clipboard)
        case "phrases": openPanel(.phrases)
        case "handwriting": openPanel(.handwriting)
        case "settings": openPanel(.settings)
        case "numbers": openPanel(.numbers)
        case "home": actions.openURL("yang://home")
        case "remote": actions.openURL("yang://remote")
        case "drive": actions.openURL("yang://drive")
        case "honor": actions.openURL("yang://honor")
        case "accounting": actions.openURL("yang://accounting")
        default: break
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
                        Text(layout.label)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(KBColor.text)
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
        T9KeyView(
            label: label, digit: digit,
            fill: KBColor.keyWhite, textColor: KBColor.text,
            secondary: KBColor.secondary,
            onTap: {
                haptic()
                if digit == "1" {
                    openPanel(.numbers)
                } else if t9Digits.count < 48 {
                    t9Digits += digit
                    t9Filter = nil
                }
            },
            onLongPress: {
                // 长按九宫格直接上屏数字。
                haptic()
                commitFirstCandidate()
                actions.insert(digit)
            })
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

    /// 26 键上滑/长按符号表（顶行数字，其余常用符号）。
    private func symbolForLetter(_ ch: Character) -> String {
        switch ch {
        case "q": return "1"
        case "w": return "2"
        case "e": return "3"
        case "r": return "4"
        case "t": return "5"
        case "y": return "6"
        case "u": return "7"
        case "i": return "8"
        case "o": return "9"
        case "p": return "0"
        case "a": return "@"
        case "s": return "#"
        case "d": return "$"
        case "f": return "%"
        case "g": return "&"
        case "h": return "-"
        case "j": return "+"
        case "k": return "("
        case "l": return ")"
        case "z": return "*"
        case "x": return "\""
        case "c": return "'"
        case "v": return ":"
        case "b": return ";"
        case "n": return "，"
        case "m": return "。"
        default: return ""
        }
    }

    private func letterKey(_ ch: Character) -> some View {
        let label = settings.layout == .english && shifted
            ? String(ch).uppercased() : String(ch)
        let symbol = symbolForLetter(ch)
        return LetterKeyView(
            label: label, symbol: symbol,
            fill: KBColor.keyWhite, textColor: KBColor.text,
            accent: KBColor.accent,
            onTap: { tapLetter(ch) },
            onSymbol: {
                haptic()
                commitFirstCandidate()
                actions.insert(symbol)
            })
    }

    private func tapLetter(_ ch: Character) {
        haptic()
        if settings.layout == .qwerty {
            if composition.count < 48 {
                composition.append(ch)
            }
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
            t9Filter = nil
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
            onLongPressEnd: { finishVoiceInsert() },
            onCursorMove: { offset in
                actions.moveCursor(offset)
            })
    }

    private func tapSpace() {
        haptic()
        if settings.layout == .t9, !t9Digits.isEmpty,
           let first = candidates.first {
            pickCandidate(first)
        } else if settings.layout == .qwerty,
                  !composition.isEmpty,
                  let first = candidates.first {
            pickCandidate(first)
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
        voiceReview = nil
        voiceReplacements = []
        voiceUseCorrected = true
        voice.start(fullAccess: actions.hasFullAccess)
        if case .denied = voice.state { panel = .voice }
    }

    /// 语音显示文本：实时 partial 经本地修正
    /// （同音/口头禅/金额/标点），可切原文。
    private var voiceDisplayText: String {
        if let review = voiceReview { return review }
        let raw = voice.transcript
        if raw.isEmpty { return "" }
        var text = voiceUseCorrected
            ? VoiceCorrector.correct(
                raw, addPunctuation: voicePunctuation)
            : raw
        for (from, to) in voiceReplacements {
            text = text.replacingOccurrences(
                of: from, with: to)
        }
        return text
    }

    private func finalVoiceText(_ raw: String) -> String {
        var text = voiceUseCorrected
            ? VoiceCorrector.correct(
                raw, addPunctuation: voicePunctuation)
            : raw.trimmingCharacters(
                in: .whitespacesAndNewlines)
        for (from, to) in voiceReplacements {
            text = text.replacingOccurrences(
                of: from, with: to)
        }
        if voiceUseCorrected, text != raw {
            KBDiag.bump("voiceCorrected")
        }
        return text
    }

    /// 松手/点上屏：默认上屏修正版。
    private func finishVoiceInsert() {
        if let review = voiceReview {
            let text = review.trimmingCharacters(
                in: .whitespacesAndNewlines)
            voiceReview = nil
            if !text.isEmpty {
                actions.insert(text)
                lastCommitted = text
                showAssociations = true
            }
            if panel == .voice { panel = nil }
            return
        }
        voice.stop { [self] text in
            let final = finalVoiceText(text)
            if !final.isEmpty {
                actions.insert(final)
                lastCommitted = final
                showAssociations = true
                if panel == .voice { panel = nil }
            } else if case .denied = voice.state {
                panel = .voice
            }
        }
    }

    /// 面板点停止：进一键修改（不直接上屏）。
    private func finishVoiceReview() {
        voice.stop { [self] text in
            let raw = text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if raw.isEmpty {
                if case .denied = voice.state {
                    panel = .voice
                }
                return
            }
            voiceOriginal = raw
            voiceReview = finalVoiceText(raw)
        }
    }

    /// 语音实时大字面板：输入框上方同区显示正在
    /// 说的内容 + 波形 + 一键修正/原文/标点/重说/
    /// 上屏；同音备选点选替换。无长说明。
    private var voiceLivePanel: some View {
        let alts = VoiceCorrector.alternatives(
            in: voiceDisplayText)
        return VStack(spacing: 10) {
            HStack(spacing: 9) {
                Circle().fill(Color.red)
                    .frame(width: 9, height: 9)
                    .opacity(voice.isListening ? 1 : 0.25)
                waveformBars(height: 24)
                Spacer()
                if voiceReview != nil {
                    Text("改一下")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(KBColor.secondary)
                }
            }
            ScrollView(showsIndicators: false) {
                Text(voiceDisplayText.isEmpty
                     ? (voice.state == .starting
                        ? "启动中…" : "正在听…")
                     : voiceDisplayText)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(
                        voiceDisplayText.isEmpty
                        ? KBColor.secondary : KBColor.text)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                    .padding(14)
                    .background(KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous))
            }
            if !alts.isEmpty {
                ScrollView(.horizontal,
                           showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(alts.enumerated()),
                                id: \.offset) { entry in
                            let alt = entry.element
                            ForEach(alt.options,
                                    id: \.self) { option in
                                Button {
                                    haptic()
                                    applyVoiceReplacement(
                                        alt.word, option)
                                } label: {
                                    Text("\(alt.word)→\(option)")
                                        .font(.footnote
                                            .weight(.semibold))
                                        .foregroundStyle(
                                            KBColor.text)
                                        .padding(.horizontal, 10)
                                        .frame(height: 30)
                                        .background(
                                            KBColor.keyWhite,
                                            in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(KBKeyButtonStyle())
                            }
                        }
                    }
                }
                .frame(height: 32)
            }
            HStack(spacing: 7) {
                voiceChip(voiceUseCorrected ? "修正" : "原文",
                          active: voiceUseCorrected) {
                    voiceUseCorrected.toggle()
                    if voiceReview != nil {
                        voiceReview = voiceUseCorrected
                            ? VoiceCorrector.correct(
                                voiceOriginal,
                                addPunctuation:
                                    voicePunctuation)
                            : voiceOriginal
                    }
                }
                voiceChip("标点", active: voicePunctuation) {
                    voicePunctuation.toggle()
                    if let review = voiceReview {
                        voiceReview = voicePunctuation
                            ? VoiceCorrector.correct(
                                review,
                                addPunctuation: true)
                            : review.trimmingCharacters(
                                in: CharacterSet(
                                    charactersIn: "。？！"))
                    }
                }
                voiceChip("重说", active: false) {
                    haptic()
                    voiceReview = nil
                    voiceReplacements = []
                    voice.clearTranscript()
                    if !voice.isListening {
                        voice.start(fullAccess:
                            actions.hasFullAccess)
                    }
                }
                Spacer(minLength: 2)
                if voice.isListening, panel == .voice {
                    voiceChip("改一下", active: false) {
                        finishVoiceReview()
                    }
                }
                Button("上屏") { finishVoiceInsert() }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .frame(height: 38)
                    .background(KBColor.accent,
                                in: Capsule())
                    .buttonStyle(KBKeyButtonStyle())
            }
        }
        .padding(.vertical, 2)
    }

    private func voiceChip(_ label: String, active: Bool,
                           action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(active ? Color.white
                                 : KBColor.text)
                .padding(.horizontal, 13)
                .frame(height: 34)
                .background(active ? KBColor.accent
                            : KBColor.keyWhite, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(KBKeyButtonStyle())
    }

    private func applyVoiceReplacement(_ from: String,
                                       _ to: String) {
        if let review = voiceReview,
           let range = review.range(of: from) {
            var next = review
            next.replaceSubrange(range, with: to)
            voiceReview = next
        } else {
            voiceReplacements.append((from, to))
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
title: "需开启完全访问",
body: "系统设置 → 通用 → 键盘 → YANG键盘")
} else if clipItems.isEmpty {
panelNotice(
icon: "doc.on.clipboard",
title: "剪贴板是空的",
body: "复制后点按上屏")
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
!current.isEmpty, current.count <= 500 {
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
            ? [] : ImeEngine.shared
                .pinyinCandidates(for: lookupPinyin)
                .candidates.map(\.text)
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
                        Text("写字找字")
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
                        finishVoiceReview()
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
                        .scaleEffect(voice.isListening
                            ? 1 + voice.level * 0.18 : 1)
                        .animation(.easeOut(duration: 0.08),
                                   value: voice.level)
                        .contentShape(Circle())
                }
                .buttonStyle(KBKeyButtonStyle())
                .accessibilityLabel(voice.isListening
                                    ? "停止并上屏" : "开始语音")
                if voice.isListening {
                    waveformBars(height: 34)
                }
                Text(voice.state == .starting
                     ? "正在启动麦克风…"
                     : voice.isListening
                        ? "正在听…说完点停止，自动上屏"
                        : "点麦克风说话，或回键盘长按空格录音松手上屏")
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
                        .transition(.opacity.combined(
                            with: .scale(scale: 0.95)))
                }
                if case .denied(let reason) = voice.state {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(Color.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                // 兜底主按钮：跳主 App 录音，回来自动上屏。
                Button {
                    haptic()
                    actions.openURL("yang://voice")
                } label: {
                    Label("在 YANG 里录",
                          systemImage: "mic.circle.fill")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(KBColor.accent, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(KBKeyButtonStyle())
                HStack(spacing: 8) {
                    smallPanelButton("授权") {
                        actions.openURL("yang://keyboard")
                    }
                    smallPanelButton("系统听写") {
                        actions.nextKeyboard()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .animation(.spring(response: 0.3,
                               dampingFraction: 0.85),
                       value: voice.transcript.isEmpty)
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
                         ? "完全访问已开启"
                         : "完全访问未开启")
                        .font(.footnote)
                        .foregroundStyle(KBColor.secondary)
                }
                HStack {
                    Text(KBDiag.summary()
                        .replacingOccurrences(
                            of: "\n", with: " · "))
                        .font(.caption2)
                        .foregroundStyle(KBColor.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("复制诊断") {
                        if actions.hasFullAccess {
                            UIPasteboard.general.string =
                                "YANG键盘诊断\n"
                                + KBDiag.summary()
                        }
                        haptic()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(KBColor.accent)
                    .buttonStyle(.plain)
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

/// 键帽按压反馈：按下缩放 + 变暗 spring，松开弹回。
/// 缩放只作用于渲染层（scaleEffect 不改变布局与
/// 命中区域），不会让点击漂移。
struct KBKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.spring(response: 0.22,
                               dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

/// 26 键字母键：按下气泡预览（放大字母浮在键上方），
/// 上滑超过阈值或长按 0.45s 气泡切成符号、松手
/// 上屏符号；普通点按上屏字母/进组字。
struct LetterKeyView: View {
    var label: String
    var symbol: String
    var fill: Color
    var textColor: Color
    var accent: Color
    var onTap: () -> Void
    var onSymbol: () -> Void

    @State private var pressing = false
    @State private var swipedUp = false
    @State private var longPressed = false
    @State private var timer: Timer?

    private var symbolArmed: Bool { swipedUp || longPressed }

    var body: some View {
        Text(label)
            .font(.system(size: 21, design: .rounded))
            .foregroundStyle(symbolArmed ? Color.white
                             : textColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(symbolArmed ? accent : fill,
                        in: RoundedRectangle(
                            cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.07),
                    radius: 1, y: 1)
            .scaleEffect(pressing ? 0.93 : 1)
            .overlay(alignment: .top) {
                if pressing {
                    Text(symbolArmed ? symbol
                         : label.uppercased())
                        .font(.system(size: 30, weight: .medium,
                                      design: .rounded))
                        .foregroundStyle(textColor)
                        .frame(width: 52, height: 56)
                        .background(
                            fill,
                            in: RoundedRectangle(
                                cornerRadius: 14,
                                style: .continuous))
                        .shadow(color: .black.opacity(0.18),
                                radius: 8, y: 3)
                        .offset(y: -62)
                        .transition(.scale(scale: 0.6,
                                           anchor: .bottom)
                            .combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .zIndex(pressing ? 10 : 0)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !pressing {
                        pressing = true
                        swipedUp = false
                        longPressed = false
                        timer?.invalidate()
                        timer = Timer.scheduledTimer(
                            withTimeInterval: 0.45,
                            repeats: false) { _ in
                            longPressed = true
                        }
                    }
                    if value.translation.height < -26 {
                        swipedUp = true
                    } else if value.translation.height > -8 {
                        swipedUp = false
                    }
                }
                .onEnded { _ in
                    timer?.invalidate()
                    timer = nil
                    let armed = symbolArmed
                    pressing = false
                    swipedUp = false
                    longPressed = false
                    if armed {
                        onSymbol()
                    } else {
                        onTap()
                    }
                })
            .animation(.spring(response: 0.24,
                               dampingFraction: 0.75),
                       value: pressing)
            .animation(.spring(response: 0.24,
                               dampingFraction: 0.75),
                       value: symbolArmed)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }
}

/// 九宫格键：点按组字，长按 0.45s 直接上屏数字，
/// 按下缩放 + 气泡预览数字。
struct T9KeyView: View {
    var label: String
    var digit: String
    var fill: Color
    var textColor: Color
    var secondary: Color
    var onTap: () -> Void
    var onLongPress: () -> Void

    @State private var pressing = false
    @State private var longPressed = false
    @State private var timer: Timer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Text(label)
                .font(.system(size: 19, weight: .medium,
                              design: .rounded))
                .foregroundStyle(longPressed ? Color.white
                                 : textColor)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
            Text(digit)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(longPressed ? Color.white
                                 : secondary)
                .padding(.top, 4)
                .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(longPressed ? KBColor.accent : fill,
                    in: RoundedRectangle(
                        cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
        .scaleEffect(pressing ? 0.94 : 1)
        .overlay(alignment: .top) {
            if pressing {
                Text(digit)
                    .font(.system(size: 30, weight: .medium,
                                  design: .rounded))
                    .foregroundStyle(textColor)
                    .frame(width: 52, height: 56)
                    .background(
                        fill,
                        in: RoundedRectangle(
                            cornerRadius: 14,
                            style: .continuous))
                    .shadow(color: .black.opacity(0.18),
                            radius: 8, y: 3)
                    .offset(y: -62)
                    .transition(.scale(scale: 0.6,
                                       anchor: .bottom)
                        .combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .zIndex(pressing ? 10 : 0)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !pressing else { return }
                pressing = true
                longPressed = false
                timer?.invalidate()
                timer = Timer.scheduledTimer(
                    withTimeInterval: 0.45,
                    repeats: false) { _ in
                    longPressed = true
                }
            }
            .onEnded { _ in
                timer?.invalidate()
                timer = nil
                let wasLong = longPressed
                pressing = false
                longPressed = false
                if wasLong {
                    onLongPress()
                } else {
                    onTap()
                }
            })
        .animation(.spring(response: 0.24,
                           dampingFraction: 0.75),
                   value: pressing)
        .animation(.spring(response: 0.24,
                           dampingFraction: 0.75),
                   value: longPressed)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }
}

/// 删除键：按下立即删一字，长按连删并加速
/// （0.09s → 0.05s → 0.03s），松手即停。
struct DeleteKeyView: View {
    var fill: Color
    var textColor: Color
    var onDelete: () -> Void

    @State private var timer: Timer?
    @State private var pressing = false
    @State private var repeatCount = 0

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(
                cornerRadius: 10, style: .continuous))
            .scaleEffect(pressing ? 0.93 : 1)
            .opacity(pressing ? 0.7 : 1)
            .animation(.spring(response: 0.22,
                               dampingFraction: 0.72),
                       value: pressing)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressing else { return }
                    pressing = true
                    repeatCount = 0
                    onDelete()
                    scheduleRepeat(after: 0.45)
                }
                .onEnded { _ in
                    pressing = false
                    timer?.invalidate()
                    timer = nil
                })
            .accessibilityLabel("删除")
            .accessibilityAddTraits(.isButton)
    }

    private func scheduleRepeat(after delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(
            withTimeInterval: delay, repeats: false) { _ in
            repeatCount += 1
            onDelete()
            // 连删加速：删得越多间隔越短。
            let next: TimeInterval = repeatCount < 6 ? 0.09
                : repeatCount < 16 ? 0.05 : 0.03
            scheduleRepeat(after: next)
        }
    }
}

/// 空格键（微信式）：中间麦克风图标；短按 = 空格/
/// 选首候选，长按 0.35s 开始录音松手上屏，
/// 左右滑动移动光标（每滑约 12pt 移一字，
/// 滑过阈值后不再触发点按/长按语音）。
struct SpaceKeyView: View {
    var fill: Color
    var textColor: Color
    var listening: Bool
    var onTap: () -> Void
    var onLongPressStart: () -> Void
    var onLongPressEnd: () -> Void
    var onCursorMove: (Int) -> Void

    @State private var timer: Timer?
    @State private var pressing = false
    @State private var longPressed = false
    @State private var cursorMoved = false
    @State private var lastCursorStep = 0

    var body: some View {
        ZStack {
            Text(cursorMoved ? "◀ ▶" : "空格")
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
                .scaleEffect(listening ? 1.25 : 1)
                .animation(.spring(response: 0.3,
                                   dampingFraction: 0.6),
                           value: listening)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(listening ? Color.red : fill,
                    in: RoundedRectangle(
                        cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
        .scaleEffect(pressing && !longPressed ? 0.96 : 1)
        .opacity(pressing && !longPressed ? 0.75 : 1)
        .animation(.spring(response: 0.22,
                           dampingFraction: 0.72),
                   value: pressing)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !pressing {
                    pressing = true
                    longPressed = false
                    cursorMoved = false
                    lastCursorStep = 0
                    timer?.invalidate()
                    timer = Timer.scheduledTimer(
                        withTimeInterval: 0.35,
                        repeats: false) { _ in
                        // 已滑动移光标就不再触发语音。
                        guard !cursorMoved else { return }
                        longPressed = true
                        onLongPressStart()
                    }
                }
                // 左右滑移光标：长按录音中不移。
                guard !longPressed else { return }
                let step = Int(value.translation.width / 12)
                if step != lastCursorStep {
                    if abs(value.translation.width) > 18 {
                        cursorMoved = true
                    }
                    if cursorMoved {
                        onCursorMove(step - lastCursorStep)
                    }
                    lastCursorStep = step
                }
            }
            .onEnded { _ in
                timer?.invalidate()
                timer = nil
                pressing = false
                if longPressed {
                    longPressed = false
                    onLongPressEnd()
                } else if !cursorMoved {
                    onTap()
                }
                cursorMoved = false
                lastCursorStep = 0
            })
        .accessibilityLabel("空格，长按语音输入，左右滑移动光标")
        .accessibilityAddTraits(.isButton)
    }
}

/// 语音采集隐藏 WebView 的 SwiftUI 包装（只挂载
/// VoiceInput 持有的那一个实例，不重建）。
struct VoiceWebView: UIViewRepresentable {
    var webView: WKWebView
    func makeUIView(context: Context) -> WKWebView {
        webView
    }
    func updateUIView(_ uiView: WKWebView,
                      context: Context) {}
}
