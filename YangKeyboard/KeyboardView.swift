import SwiftUI
import UIKit
import WebKit

/// YANG 键盘主界面（6.3 输入法完全重构）：
/// 浅灰底 + 白键（圆角 10、轻阴影）+ 灰功能键，
/// 深色模式适配；默认九宫格（T9），可切 26 键拼音 /
/// 英文 26 键（键盘选择面板，持久化）。
/// 工具栏固定：Y 标识展开功能 + 语音/表情/剪贴板
/// + 右侧收起；每个功能只有一个入口，功能面板
/// 两页不重复、也不与工具栏重复（7.1 去重复）。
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
    case t9, qwerty, wubi, shuangpin, english
    var label: String {
        switch self {
        case .t9: return "九宫格"
        case .qwerty: return "26键拼音"
        case .wubi: return "五笔"
        case .shuangpin: return "双拼"
        case .english: return "英文"
        }
    }
    var detail: String {
        switch self {
        case .t9: return "默认 · 按数字键组拼音选词"
        case .qwerty: return "全键盘敲拼音选词"
        case .wubi: return "五笔编码选词"
        case .shuangpin: return "小鹤双拼选词"
        case .english: return "26键英文直接上屏"
        }
    }
}

enum KBPanel: Equatable {
    case feature, emoji, clipboard, phrases
    case voice, settings, keyboardSelect, numbers
    case candidates, textTools
}

/// 键盘设置，存 App Group 与主 App 共享
/// （无完全访问时退回标准 defaults，照样持久化在本机）。
final class KBSettings: ObservableObject {
    static let suite = "group.com.yang.workbench"
    private let defaults: UserDefaults

    @Published var height: Double {
        didSet { defaults.set(height, forKey: "yang-kb-height") }
    }
    /// 默认九宫格；用户在键盘选择里改过才变，持久化。
    @Published var layout: KBLayout {
        didSet {
            defaults.set(layout.rawValue,
                         forKey: "yang-kb-layout")
            if layout != .english {
                lastChineseLayout = layout
                defaults.set(layout.rawValue,
                             forKey: "yang-kb-layout-zh")
            }
        }
    }
    /// 中/英切换回来时恢复的中文键盘（九宫格/26键），
    /// 不再一律跳回九宫格。
    private(set) var lastChineseLayout: KBLayout
    // 7.4 候选权重开关（与 ImeEngine 同 key）。
    @Published var fuzzy: Bool {
        didSet { defaults.set(fuzzy, forKey: "yang-kb-fuzzy") }
    }
    @Published var hotwords: Bool {
        didSet { defaults.set(hotwords,
                              forKey: "yang-kb-hotwords") }
    }
    @Published var offline: Bool {
        didSet { defaults.set(offline,
                              forKey: "yang-kb-offline") }
    }
    @Published var online: Bool {
        didSet { defaults.set(online, forKey: "yang-kb-online") }
    }
    @Published var emojiAssoc: Bool {
        didSet { defaults.set(emojiAssoc,
                              forKey: "yang-kb-emoji-assoc") }
    }
    @Published var learning: Bool {
        didSet { defaults.set(learning,
                              forKey: "yang-kb-learning") }
    }
    /// 震动/视觉反馈强度 0关 1弱 2中 3强。
    @Published var hapticLevel: Int {
        didSet { defaults.set(hapticLevel,
                              forKey: "yang-kb-haptic-level") }
    }

    init() {
        defaults = UserDefaults(suiteName: Self.suite) ?? .standard
        let h = defaults.double(forKey: "yang-kb-height")
        height = h >= 250 && h <= 390 ? h : 308
        let savedLayout = KBLayout(
            rawValue: defaults.string(
                forKey: "yang-kb-layout") ?? "") ?? .t9
        layout = savedLayout
        let savedZh = KBLayout(
            rawValue: defaults.string(
                forKey: "yang-kb-layout-zh") ?? "")
        lastChineseLayout = (savedZh != nil
            && savedZh != .english) ? savedZh!
            : (savedLayout != .english ? savedLayout : .t9)
        fuzzy = defaults.object(forKey: "yang-kb-fuzzy")
            as? Bool ?? true
        hotwords = defaults.bool(forKey: "yang-kb-hotwords")
        offline = defaults.bool(forKey: "yang-kb-offline")
        online = defaults.bool(forKey: "yang-kb-online")
        emojiAssoc = defaults.object(
            forKey: "yang-kb-emoji-assoc") as? Bool ?? true
        learning = defaults.object(forKey: "yang-kb-learning")
            as? Bool ?? true
        let hl = defaults.object(forKey: "yang-kb-haptic-level")
            as? Int ?? 1
        hapticLevel = min(max(hl, 0), 3)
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
    /// 密码框（isSecureTextEntry）：不学习、不联想、
    /// 不记剪贴板。iOS 多数密码框只给系统键盘，
    /// 这里再兜一层。
    var isSecure: () -> Bool = { false }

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
    /// 自定义快捷符号（左字符下滑直达，长按符号增删）。
    @State private var customSymbols: [String] = []
    /// 工具栏固定项（长按功能卡增删，默认空，
    /// 中间不堆按钮；固定后功能面板不再重复）。
    @State private var toolbarPins: [String] = []
    @State private var clipRecord = true
    /// 候选上方小字筛选：点小字按编码过滤候选。
    @State private var candidateFilter: String?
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
    @State private var voiceReplacements: [(String, String)] = []
    @State private var lastVoiceDiagAt = Date.distantPast
    @State private var lastHapticAt = Date.distantPast
    /// 长按空格语音：实时文字直接进输入框，
    /// 这里记已插入的 partial，更新时先删后插。
    @State private var voiceFromSpace = false
    @State private var voiceInserted = ""
    @State private var voiceCancelled = false
    /// 长按菜单改权重后 +1，强制候选重算。
    @State private var candidateTick = 0

    private var composing: Bool {
        panel == nil && (!composition.isEmpty
            || !t9Digits.isEmpty || !englishWord.isEmpty)
    }

    /// 引擎结果：候选（带 consumed）+ 切分显示 +
    /// T9 拼音筛选选项。组字串再长也有候选。
    /// 上下文（已输入文字尾部）喂引擎做预判加权；
    /// 密码框不读上下文。
    private var imeContext: String {
        guard !actions.isSecure() else { return "" }
        let before = actions.contextBefore()
        let base = before.isEmpty ? lastCommitted : before
        return String(base.suffix(12))
    }

    private var imeResult: ImeResult {
        _ = candidateTick
        let context = imeContext
        switch settings.layout {
        case .english:
            return ImeResult(candidates:
                ImeEngine.shared.englishCandidates(
                    for: englishWord, context: context))
        case .qwerty:
            return ImeEngine.shared
                .pinyinCandidates(for: composition,
                                  context: context)
        case .wubi:
            return ImeEngine.shared
                .wubiCandidates(for: composition,
                                context: context)
        case .shuangpin:
            return ImeEngine.shared
                .shuangpinCandidates(for: composition,
                                     context: context)
        case .t9:
            return ImeEngine.shared.t9Candidates(
                for: t9Digits, syllableFilter: t9Filter,
                context: context)
        }
    }

    private var candidates: [ImeCandidate] {
        imeResult.candidates
    }

    /// 展示用候选：组字串本身已在左侧切分胶囊
    /// （点它上屏原文），候选里不再重复放一条。
    private var displayCandidates: [ImeCandidate] {
        let shown = candidates.filter { $0.kind != .raw }
        let base = shown.isEmpty ? candidates : shown
        guard let filter = candidateFilter else { return base }
        let filtered = base.filter {
            $0.code.hasPrefix(filter)
        }
        return filtered.isEmpty ? base : filtered
    }

    var body: some View {
        GeometryReader { geo in
            let totalW = geo.size.width
            ZStack {
                // 底部颜色统一微渐变：上浅下稍深，
                // 一整块不分段。
                LinearGradient(
                    colors: [KBColor.background,
                             KBColor.keyGray.opacity(0.45)],
                    startPoint: .top,
                    endPoint: .bottom)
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
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(width: totalW,
                       height: CGFloat(settings.height))
                // 语音采集隐藏 WebView：挂在层级里
                // getUserMedia 才可能工作，2×2 近透明、
                // 不接点击。
                if voice.isListening && voiceFromSpace {
                    voiceFullOverlay
                        .transition(.opacity)
                }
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
            loadCustomSymbols()
            toolbarPins = KBSettings.sharedDefaults()
                .stringArray(forKey: "yang-kb-toolbar") ?? []
            clipRecord = KBSettings.sharedDefaults()
                .object(forKey: "yang-kb-clip-record") as? Bool
                ?? true
            consumePendingVoice()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .yangKeyboardWillAppear)) { _ in
            refreshTick += 1
            consumePendingVoice()
        }
        .onChange(of: t9Digits) { _ in
            candidateFilter = nil
        }
        .onChange(of: composing) { isComposing in
            if !isComposing, panel == .candidates {
                panel = nil
            }
        }
        .onChange(of: composition) { _ in
            candidateFilter = nil
            if candidates.contains(where: {
                $0.kind == .correction }) {
                KBDiag.bump("correctionShown")
            }
            if !composition.isEmpty {
                showAssociations = false
            }
        }
        .onChange(of: voice.transcript) { text in
            if voiceFromSpace && voice.isListening
                && !voiceCancelled {
                syncVoicePartial(text)
            }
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
        case .voice: return "voice"
        case .settings: return "settings"
        case .keyboardSelect: return "keyboardSelect"
        case .numbers: return "numbers"
        case .candidates: return "candidates"
        case .textTools: return "textTools"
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
            } else if composing || panel == .candidates {
                // 组字优先：选一段后剩余组字的候选
                // 不能被联想栏遮住。
                candidateBar
                    .transition(.opacity.combined(
                        with: .offset(y: 6)))
            } else if showAssociations, panel == nil,
                      !associations.isEmpty {
                associationBar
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
        // 左上菜单：点开功能面板，再点收起回键盘。
        // 中间默认空，只有用户长按功能卡固定上来的
        // 项（可编辑）；右侧系统键弱化。
        HStack(spacing: 8) {
            Button {
                if panel != nil {
                    closePanel()
                } else {
                    panel = .feature
                }
                haptic()
            } label: {
                YangMark(size: 34)
                    .clipShape(Circle())
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(
                        panel != nil
                            ? KBColor.accent : .clear,
                        lineWidth: 2))
                    .contentShape(Circle())
            }
            .buttonStyle(KBKeyButtonStyle())
            .accessibilityLabel(
                panel != nil ? "收起菜单" : "展开菜单")
            ForEach(toolbarPins, id: \.self) { id in
                if let item = Self.featureItems
                    .first(where: { $0.2 == id }) {
                    circleButton(symbol: item.0,
                                 label: item.1) {
                        runFeature(id)
                    }
                }
            }
            Spacer(minLength: 0)
            if actions.needsSwitchKey {
                weakCircleButton(symbol: "globe",
                                 label: "切换键盘") {
                    actions.nextKeyboard()
                }
            }
            weakCircleButton(symbol: "chevron.down",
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

    /// 功能全集（面板与工具栏共用一份，不重复定义）。
    /// 去主页/远程/网盘/荣耀/记账跳转、去手写。
    static let featureItems: [(String, String, String)] = [
        ("mic.fill", "语音", "voice"),
        ("face.smiling", "表情", "emoji"),
        ("doc.on.clipboard", "剪贴板", "clipboard"),
        ("text.bubble", "常用语", "phrases"),
        ("wand.and.stars", "润色", "textTools"),
        ("keyboard", "键盘", "keyboardSelect"),
        ("slider.horizontal.3", "设置", "settings"),
        ("doc.text", "复制诊断", "diag"),
        ("trash", "清空学习", "clearLearn"),
    ]

    /// 长按功能卡：固定到工具栏 / 取消固定。
    private func toggleToolbarPin(_ id: String) {
        haptic()
        if let i = toolbarPins.firstIndex(of: id) {
            toolbarPins.remove(at: i)
        } else if toolbarPins.count < 4 {
            toolbarPins.append(id)
        }
        KBSettings.sharedDefaults().set(
            toolbarPins, forKey: "yang-kb-toolbar")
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

    /// 系统键（地球/收起）弱化：小图标、淡色、无底，
    /// 不跟常用功能抢注意力，中间留给按键本身。
    private func weakCircleButton(symbol: String, label: String,
                                  action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(KBColor.secondary.opacity(0.75))
                .frame(width: 30, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(KBKeyButtonStyle())
        .accessibilityLabel(label)
    }

    private func togglePanel(_ target: KBPanel) {
        if panel == .voice && target != .voice { voice.cancel() }
        panel = panel == target ? nil : target
    }

    private func closePanel() {
        if panel == .voice { voice.cancel() }
        // 语音草稿不随关面板丢弃：留在大字面板，
        // 由上屏/重说/放弃明确处理。
        panel = nil
    }

    private func openPanel(_ target: KBPanel) {
        if panel == .voice && target != .voice { voice.cancel() }
        panel = target
        if target == .clipboard { loadClipboard() }
    }

    private var associations: [String] {
        guard !actions.isSecure() else { return [] }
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
                            if !lastCommitted.isEmpty {
                                ImeEngine.shared.learnContext(
                                    prev: lastCommitted,
                                    text: word)
                            }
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
                    ForEach(Array(displayCandidates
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
        VStack(spacing: 0) {
            // 上方小字：编码，点它按字母筛选候选，
            // 再点取消；快捷定位同编码候选。
            if !cand.code.isEmpty,
               settings.layout != .english {
                Button {
                    haptic()
                    candidateFilter =
                        candidateFilter == cand.code
                        ? nil : cand.code
                } label: {
                    Text(cand.code)
                        .font(.system(size: 9,
                                      weight: .semibold))
                        .foregroundStyle(
                            candidateFilter == cand.code
                            ? Color.white : KBColor.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(height: 13)
                        .background(
                            candidateFilter == cand.code
                            ? KBColor.accent
                            : KBColor.keyGray.opacity(0.45),
                            in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Button {
                pickCandidate(cand)
            } label: {
                HStack(spacing: 4) {
                    Text(cand.text)
                    if cand.kind == .custom {
                        Text("短")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KBColor.accent)
                    } else if cand.kind == .correction {
                        Text("改")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KBColor.accent)
                    }
                }
                .font(.body.weight(
                    first ? .semibold : .regular))
                .foregroundStyle(first ? Color.white
                                 : KBColor.text)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(
                    first ? KBColor.accent
                    : KBColor.keyWhite,
                    in: RoundedRectangle(
                        cornerRadius: 10,
                        style: .continuous))
                .shadow(color: .black.opacity(0.05),
                        radius: 1, y: 1)
                .contentShape(Rectangle())
            }
            .buttonStyle(KBKeyButtonStyle())
            .contextMenu { candidateMenu(cand) }
        }
        .transition(.scale(scale: 0.85)
            .combined(with: .opacity))
    }

    /// 长按候选菜单：固定置顶 / 删除该词 /
    /// 加自定义短语 / 复制。改完候选立即重排。
    @ViewBuilder
    private func candidateMenu(_ cand: ImeCandidate)
        -> some View {
        let pinned = ImeEngine.shared.isPinned(
            code: cand.code, text: cand.text)
        Button {
            ImeEngine.shared.setPinned(
                !pinned, code: cand.code, text: cand.text)
            candidateTick += 1
            haptic()
        } label: {
            Label(pinned ? "取消置顶" : "固定置顶",
                  systemImage: pinned ? "pin.slash" : "pin")
        }
        Button {
            ImeEngine.shared.addCustomPhrase(
                code: cand.code, text: cand.text)
            addPhrase(cand.text)
            candidateTick += 1
            haptic()
        } label: {
            Label("加自定义短语", systemImage: "text.badge.plus")
        }
        Button {
            if actions.hasFullAccess {
                UIPasteboard.general.string = cand.text
            }
            haptic()
        } label: {
            Label(actions.hasFullAccess ? "复制" : "复制（需完全访问）",
                  systemImage: "doc.on.doc")
        }
        Button(role: .destructive) {
            ImeEngine.shared.demote(
                code: cand.code, text: cand.text)
            candidateTick += 1
            haptic()
        } label: {
            Label("删除该词", systemImage: "trash")
        }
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
                    ForEach(Array(displayCandidates
                        .enumerated()),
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
                        .contextMenu {
                            candidateMenu(item.element)
                        }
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
            Text(voiceDisplayText.isEmpty
                 ? (voice.state == .starting
                    ? "启动中…" : "正在听…")
                 : voiceDisplayText)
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
        let secure = actions.isSecure()
        switch settings.layout {
        case .english:
            for _ in englishWord { actions.deleteBackward() }
            actions.insert(cand.text + " ")
            englishWord = ""
        case .qwerty, .wubi, .shuangpin:
            actions.insert(cand.text)
            if !secure {
                ImeEngine.shared.learn(code: cand.code,
                                       text: cand.text)
            }
            composition = String(
                composition.dropFirst(
                    min(cand.consumed, composition.count)))
        case .t9:
            actions.insert(cand.text)
            if !secure {
                ImeEngine.shared.learn(code: cand.code,
                                       text: cand.text)
            }
            t9Digits = String(
                t9Digits.dropFirst(
                    min(cand.consumed, t9Digits.count)))
            t9Filter = nil
        }
        if settings.layout != .english {
            if secure {
                // 密码框不记录、不联想。
                lastCommitted = ""
                showAssociations = false
            } else {
                if !lastCommitted.isEmpty,
                   composition.isEmpty, t9Digits.isEmpty {
                    ImeEngine.shared.learnContext(
                        prev: lastCommitted, text: cand.text)
                }
                lastCommitted = cand.text
                // 还有剩余组字时继续出候选，不切联想。
                showAssociations = composition.isEmpty
                    && t9Digits.isEmpty
            }
        }
        // 候选网格里选完最后一段自动收回键盘。
        if panel == .candidates, !composing {
            panel = nil
        }
    }

    private func haptic() {
        guard actions.hasFullAccess,
              settings.hapticLevel > 0 else { return }
        // 连删等高频调用节流，避免震动叠成一片。
        let now = Date()
        guard now.timeIntervalSince(lastHapticAt) > 0.045
        else { return }
        lastHapticAt = now
        let style: UIImpactFeedbackGenerator.FeedbackStyle =
            settings.hapticLevel >= 3 ? .heavy
            : settings.hapticLevel == 2 ? .medium : .light
        UIImpactFeedbackGenerator(style: style)
            .impactOccurred()
    }

    /// 删除键下滑：删一词（到上一个标点/空格为止，
    /// 最多 12 字）；组字中先清组字。
    private func deleteLastWord() {
        haptic()
        if !composition.isEmpty || !t9Digits.isEmpty
            || !englishWord.isEmpty {
            clearComposition()
            return
        }
        let before = actions.contextBefore()
        guard !before.isEmpty else { return }
        var count = 0
        for ch in before.reversed() {
            if count >= 12 { break }
            if count > 0,
               "，。？！、；：,.?!;: \n".contains(ch) {
                break
            }
            count += 1
        }
        for _ in 0..<max(count, 1) {
            actions.deleteBackward()
        }
        lastCommitted = ""
    }

    private func clearComposition() {
        composition = ""
        t9Digits = ""
        englishWord = ""
        t9Filter = nil
    }

    /// 组字未上屏时先上屏整句首选（标点/换行前调用）。
    private func commitFirstCandidate() {
        if settings.layout != .english,
           settings.layout != .t9, !composition.isEmpty {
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
        case .numbers: numberKeys
        case .emoji: emojiPanel
        case .clipboard: clipboardPanel
        case .phrases: phrasesPanel
        case .voice: voicePanel
        case .settings: settingsPanel
        case .textTools: textToolsPanel
        }
        }
    }

    @ViewBuilder
    private var keyboardKeys: some View {
        switch settings.layout {
        case .t9: t9Keys
        case .qwerty, .wubi, .shuangpin, .english: letterKeys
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
        // 固定到工具栏的项不在面板重复出现；
        // 长按卡片固定/取消。两页以内左右滑。
        let items = Self.featureItems.filter {
            !toolbarPins.contains($0.2)
        }
        let pages: [[(String, String, String)]] = stride(
            from: 0, to: max(items.count, 1), by: 8).map {
            Array(items[$0..<min($0 + 8, items.count)])
        }
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                circleButton(symbol: "chevron.up",
                             label: "收回键盘") {
                    closePanel()
                }
                Spacer()
                if pages.count > 1 {
                    circleButton(symbol: "chevron.left",
                                 label: "上一页") {
                        setFeaturePage(0)
                    }
                    circleButton(symbol: "chevron.right",
                                 label: "下一页") {
                        setFeaturePage(1)
                    }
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
                                .onLongPressGesture {
                                    toggleToolbarPin(
                                        entry.element.2)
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
            if pages.count > 1 {
                HStack(spacing: 8) {
                    ForEach(pages.indices, id: \.self) { page in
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
        case "clipboard":
            openPanel(.clipboard)
            loadClipboard()
        case "keyboardSelect": openPanel(.keyboardSelect)
        case "phrases": openPanel(.phrases)
        case "textTools": openPanel(.textTools)
        case "settings": openPanel(.settings)
        case "diag":
            if actions.hasFullAccess {
                UIPasteboard.general.string =
                    "YANG键盘诊断\n" + KBDiag.summary()
            }
            haptic()
        case "clearLearn":
            ImeEngine.shared.clearLearning()
            haptic()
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
        VStack(spacing: 10) {
            panelHeader("键盘选择")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(KBLayout.allCases, id: \.self) { layout in
                        Button {
                            settings.layout = layout
                            clearComposition()
                            closePanel()
                            haptic()
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: layout == .t9
                                      ? "grid" : "keyboard")
                                    .font(.system(
                                        size: 20,
                                        weight: .medium))
                                Text(layout.label)
                                    .font(.subheadline
                                        .weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName:
                                    settings.layout == layout
                                    ? "checkmark.circle.fill"
                                    : "circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(
                                        settings.layout == layout
                                        ? KBColor.accent
                                        : KBColor.keyGray)
                            }
                            .foregroundStyle(KBColor.text)
                            .frame(width: 84, height: 96)
                            .background(
                                KBColor.keyWhite,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous))
                            .overlay(RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous)
                                .stroke(settings.layout == layout
                                        ? KBColor.accent
                                        : .clear, lineWidth: 2))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(KBKeyButtonStyle())
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
            Spacer(minLength: 0)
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
        return VStack(spacing: 7) {
            HStack(spacing: 7) {
                VStack(spacing: 7) {
                    ForEach(punct, id: \.self) { p in
                        PunctKeyView(text: p,
                                     onTap: {
                                         insertPunctuation(p)
                                     },
                                     onSwipeDown: {
                                         openCustomSymbols()
                                     })
                    }
                }
                .frame(width: 46)
                VStack(spacing: 7) {
                    ForEach(Array(center.enumerated()),
                            id: \.offset) { item in
                        HStack(spacing: 7) {
                            ForEach(item.element, id: \.1) { key in
                                t9Key(label: key.0, digit: key.1)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                VStack(spacing: 7) {
                    DeleteKeyView(fill: KBColor.keyGray,
                                  textColor: KBColor.text,
                                  onDelete: { tapDelete() },
                                  onSwipeUp: {
                                      haptic()
                                      clearComposition()
                                  },
                                  onSwipeDown: {
                                      deleteLastWord()
                                  })
                    .frame(maxHeight: .infinity)
                    grayKey(text: "重输") {
                        haptic()
                        t9Digits = ""
                        composition = ""
                    }
                    .frame(maxHeight: .infinity)
                    grayKey(text: "、") {
                        insertPunctuation("、")
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(width: 52)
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
                    symbolPage = 1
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
                              textColor: KBColor.text,
                              onDelete: { tapDelete() },
                              onSwipeUp: {
                                  haptic()
                                  clearComposition()
                              },
                              onSwipeDown: {
                                  deleteLastWord()
                              })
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
        if settings.layout != .english {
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

    // MARK: - 底行：符 | 123 | 空格（正中间）| 中/英 | 换行
    // （符号在九宫格 1 键 / 数字面板 #+=，底行
    // 不再放重复的「符号」键，空格更宽。）

    private var bottomRow: some View {
        // 左右各两键等宽，空格正居中；两侧系统/功能键
        // 弱化成灰键，空格是底行唯一白键。
        HStack(spacing: 6) {
            PunctKeyView(text: "符",
                         onTap: {
                             symbolPage = 1
                             openPanel(.numbers)
                         },
                         onSwipeDown: {
                             openCustomSymbols()
                         })
            .frame(width: 46)
            grayKey(text: "123") {
                symbolPage = 0
                openPanel(.numbers)
            }
            .frame(width: 46)
            spaceKey
            grayKey(text: settings.layout == .english
                    ? "中" : "中/英") {
                haptic()
                clearComposition()
                settings.layout = settings.layout == .english
                    ? settings.lastChineseLayout : .english
            }
            .frame(width: 46)
            grayKey(text: actions.returnLabel) {
                tapReturn()
            }
            .frame(width: 46)
        }
        .frame(height: 50)
    }

    /// 左字符下滑：直达自定义快捷符号页。
    private func openCustomSymbols() {
        haptic()
        symbolPage = 1
        openPanel(.numbers)
    }

    private func loadCustomSymbols() {
        let saved = KBSettings.sharedDefaults()
            .stringArray(forKey: "yang-kb-custom-symbols")
        customSymbols = saved
            ?? ["¥", "%", "@", "#", "&", "*", "+", "="]
    }

    /// 长按符号增删自定义快捷（持久化）。
    private func toggleCustomSymbol(_ symbol: String) {
        haptic()
        if let i = customSymbols.firstIndex(of: symbol) {
            customSymbols.remove(at: i)
        } else {
            customSymbols.insert(symbol, at: 0)
            customSymbols = Array(customSymbols.prefix(16))
        }
        KBSettings.sharedDefaults().set(
            customSymbols, forKey: "yang-kb-custom-symbols")
    }

    /// 空格键：中间麦克风图标提示；短按空格/选首候选，
    /// 长按（0.3s）开始录音，松手结束并上屏。
    private var spaceKey: some View {
        SpaceKeyView(
            fill: KBColor.keyWhite,
            textColor: KBColor.secondary,
            listening: voice.isListening,
            onTap: { tapSpace() },
            onLongPressStart: { startVoiceFromSpace() },
            onLongPressEnd: { finishVoiceFromSpace() },
            onSwipeUpCancel: { cancelVoiceFromSpace() },
            onCursorMove: { offset in
                actions.moveCursor(offset)
            })
    }

    private func tapSpace() {
        haptic()
        if settings.layout == .t9, !t9Digits.isEmpty,
           let first = candidates.first {
            pickCandidate(first)
        } else if settings.layout != .english,
                  settings.layout != .t9,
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
        voiceFromSpace = true
        voiceInserted = ""
        voiceCancelled = false
        voice.start(fullAccess: actions.hasFullAccess)
        if case .denied = voice.state {
            voiceFromSpace = false
            panel = .voice
        }
    }

    /// 实时 partial 直接进输入框：删掉上一版再插新版，
    /// 说话时输入框里就是正在识别的文字。
    private func syncVoicePartial(_ raw: String) {
        let text = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard text != voiceInserted else { return }
        for _ in voiceInserted { actions.deleteBackward() }
        if !text.isEmpty { actions.insert(text) }
        voiceInserted = text
    }

    /// 上滑撤回：停识别、删掉已实时插入的文字。
    private func cancelVoiceFromSpace() {
        guard voiceFromSpace, !voiceCancelled else { return }
        voiceCancelled = true
        haptic()
        voice.cancel()
        for _ in voiceInserted { actions.deleteBackward() }
        voiceInserted = ""
        voiceFromSpace = false
    }

    /// 松手：修正版替换实时文字，进编辑面板
    /// （可撤回/完成，不重复上屏）。
    private func finishVoiceFromSpace() {
        guard voiceFromSpace else {
            finishVoiceInsert()
            return
        }
        if voiceCancelled {
            voiceCancelled = false
            return
        }
        voice.stop { [self] text in
            let final = finalVoiceText(text)
            for _ in voiceInserted {
                actions.deleteBackward()
            }
            voiceInserted = ""
            voiceFromSpace = false
            if final.isEmpty {
                voice.showNotice(
                    "没听清，再试一次，或点下面在 YANG 里录。")
                panel = .voice
                return
            }
            actions.insert(final)
            voiceInserted = final
            lastCommitted = final
            showAssociations = true
            voiceOriginal = text
            voiceReview = final
            panel = .voice
        }
    }

    /// 全键盘语音动画：整面微渐变 + 波形 + 实时字，
    /// 不接点击，手指还在空格上。
    private var voiceFullOverlay: some View {
        ZStack {
            LinearGradient(
                colors: [KBColor.accent.opacity(0.20),
                         KBColor.background.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom)
            VStack(spacing: 12) {
                waveformBars(height: 44)
                Text(voiceDisplayText.isEmpty
                     ? "正在听…"
                     : voiceDisplayText)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(KBColor.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 24)
                Text("上滑撤回 · 松手完成")
                    .font(.caption)
                    .foregroundStyle(KBColor.secondary)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.18),
                   value: voice.isListening)
    }

    /// 语音显示文本：实时 partial 经本地修正
    /// （同音/口头禅/金额/标点），可切原文。
    private var voiceDisplayText: String {
        if let review = voiceReview { return review }
        let raw = voice.transcript
        if raw.isEmpty { return "" }
        var text = voiceUseCorrected
            ? VoiceCorrector.correct(
                raw, addPunctuation: true)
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
                raw, addPunctuation: true)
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
            } else {
                // 没听清不静默：打开语音面板说人话，
                // 草稿（若有）保留可重说。
                voice.showNotice(
                    "没听清，再试一次，或点下面在 YANG 里录。")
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
                voice.showNotice(
                    "没听清，再试一次，或点下面在 YANG 里录。")
                panel = .voice
                return
            }
            voiceOriginal = raw
            voiceReview = finalVoiceText(raw)
        }
    }

    /// 语音编辑面板：松手后看修正结果，
    /// 撤回/重说/完成。无长说明。
    private var voiceLivePanel: some View {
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
            HStack(spacing: 7) {
                // 纠错简化：默认修正，只留撤回/重说/完成。
                if voiceReview != nil {
                    voiceChip("撤回", active: false) {
                        haptic()
                        for _ in voiceInserted {
                            actions.deleteBackward()
                        }
                        voiceInserted = ""
                        voiceReview = nil
                        voiceReplacements = []
                        if panel == .voice { panel = nil }
                    }
                }
                voiceChip("重说", active: false) {
                    haptic()
                    for _ in voiceInserted {
                        actions.deleteBackward()
                    }
                    voiceInserted = ""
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
                Button(voiceInserted.isEmpty ? "上屏" : "完成") {
                    if voiceInserted.isEmpty {
                        finishVoiceInsert()
                    } else {
                        voiceInserted = ""
                        voiceReview = nil
                        panel = nil
                    }
                }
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
let allSymbols = ["｛", "｝", "＃", "％",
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
ForEach(customSymbols + allSymbols.filter {
!customSymbols.contains($0)
}, id: \.self) { s in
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
.frame(width: 46)
grayKey(text: "返回") { closePanel()}
.frame(width: 46)
spaceKey
DeleteKeyView(fill: KBColor.keyGray,
textColor: KBColor.text,
onDelete: { actions.deleteBackward() },
onSwipeUp: { clearComposition() },
onSwipeDown: { deleteLastWord() })
.frame(width: 46)
grayKey(text: actions.returnLabel) {
actions.insert("\n")
}
.frame(width: 46)
}
.frame(height: 50)
}
}

private func symbolKey(_ s: String) -> some View {
let isCustom = customSymbols.contains(s)
return SymbolKeyView(
text: s,
isCustom: isCustom,
onTap: {
haptic()
actions.insert(s)
},
onLongPress: {
toggleCustomSymbol(s)
})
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
// 跨分类去重：常用里有的，脸/手势里不再重复。
let dedupedCategories: [(String, [String])] = {
var seen = Set<String>()
return categories.map { cat in
(cat.0, cat.1.filter { seen.insert($0).inserted })
}
}()
return VStack(spacing: 6) {
HStack(spacing: 6) {
ForEach(dedupedCategories.indices, id: \.self) { i in
Button(dedupedCategories[i].0) { emojiCategory = i}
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
ForEach(dedupedCategories[emojiCategory].1,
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
.simultaneousGesture(
DragGesture(minimumDistance: 24)
.onEnded { value in
guard abs(value.translation.width)
> abs(value.translation.height) * 1.5
else { return }
if value.translation.width < -40 {
emojiCategory = min(
emojiCategory + 1,
dedupedCategories.count - 1)
haptic()
} else if value.translation.width > 40 {
emojiCategory = max(emojiCategory - 1, 0)
haptic()
}
})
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
HStack(spacing: 8) {
Text("剪贴板")
.font(.subheadline.weight(.semibold))
.foregroundStyle(KBColor.text)
Spacer()
Button(clipRecord ? "记录开" : "记录关") {
clipRecord.toggle()
KBSettings.sharedDefaults().set(
clipRecord, forKey: "yang-kb-clip-record")
haptic()
}
.font(.footnote.weight(.semibold))
.foregroundStyle(clipRecord
? KBColor.accent : KBColor.secondary)
.buttonStyle(.plain)
Button("清空") {
clipItems = []
KBSettings.sharedDefaults().set(
[String](), forKey: "yang-kb-clip-history")
haptic()
}
.font(.footnote.weight(.semibold))
.foregroundStyle(KBColor.secondary)
.buttonStyle(.plain)
Button("返回键盘") { closePanel() }
.font(.footnote.weight(.semibold))
.foregroundStyle(KBColor.accent)
.buttonStyle(.plain)
}
.frame(height: 30)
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
if clipRecord, !actions.isSecure(),
let current = UIPasteboard.general.string?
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
ForEach(section.1.filter {
!customPhrases.contains($0)
}, id: \.self) { p in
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

    // MARK: - 语音面板（未录音时：开始 / 兜底）

    private var voicePanel: some View {
        VStack(spacing: 14) {
            panelHeader("语音")
            Spacer(minLength: 0)
            Button {
                haptic()
                voiceReview = nil
                voiceInserted = ""
                voiceFromSpace = false
                voice.start(fullAccess: actions.hasFullAccess)
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(KBColor.accent, in: Circle())
                    .shadow(color: KBColor.accent.opacity(0.35),
                            radius: 10, y: 4)
                    .contentShape(Circle())
            }
            .buttonStyle(KBKeyButtonStyle())
            .accessibilityLabel("开始语音输入")
            if case .denied(let message) = voice.state {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(KBColor.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("打开 YANG 语音") {
                    actions.openURL("yang://voice")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KBColor.accent)
                .buttonStyle(.plain)
            } else {
                Text("点麦克风说话，或长按空格")
                    .font(.footnote)
                    .foregroundStyle(KBColor.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    // MARK: - 键盘设置（只留高度，默认好用）
    // 布局在「键盘选择」一个入口；工具栏固定；
    // 单手/悬浮/定制已砍，不堆设置。

    private var settingsPanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                panelHeader("键盘设置")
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
                // 候选权重开关：纯离线一键关联网与热词；
                // 联网/热词各自独立开关。热词为本地表，
                // 不发请求；联网当前只影响语音识别路线。
                settingToggle("纯离线", isOn: $settings.offline)
                settingToggle("联网能力", isOn: $settings.online)
                    .disabled(settings.offline)
                    .opacity(settings.offline ? 0.45 : 1)
                settingToggle("热词", isOn: $settings.hotwords)
                    .disabled(settings.offline)
                    .opacity(settings.offline ? 0.45 : 1)
                settingToggle("模糊拼音", isOn: $settings.fuzzy)
                settingToggle("个人学习", isOn: $settings.learning)
                settingToggle("表情联想",
                              isOn: $settings.emojiAssoc)
                HStack {
                    Text("按键反馈")
                        .font(.subheadline)
                        .foregroundStyle(KBColor.text)
                    Spacer()
                    Picker("按键反馈",
                           selection: $settings.hapticLevel) {
                        Text("关").tag(0)
                        Text("弱").tag(1)
                        Text("中").tag(2)
                        Text("强").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 168)
                }
                HStack(spacing: 6) {
                    Image(systemName: actions.hasFullAccess
                          ? "checkmark.circle.fill" : "lock.fill")
                        .foregroundStyle(actions.hasFullAccess
                            ? KBColor.accent : KBColor.secondary)
                    Text(actions.hasFullAccess
                         ? "完全访问已开启"
                         : "完全访问未开启（语音/剪贴板需要）")
                        .font(.footnote)
                        .foregroundStyle(KBColor.secondary)
                }
                Text("YANG 键盘 7.4")
                    .font(.caption2)
                    .foregroundStyle(KBColor.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private func settingToggle(_ title: String,
                               isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(KBColor.text)
        }
        .tint(KBColor.accent)
        .onChange(of: isOn.wrappedValue) { _ in
            candidateTick += 1
        }
    }

    // MARK: - 文本工具（本地规则润色/精简，
    // 翻译仅小词典、未接入在线翻译，如实标注）

    private var textToolsPanel: some View {
        let source = String(actions.contextBefore()
            .suffix(120))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 6) {
            panelHeader("润色")
            if source.isEmpty {
                panelNotice(
                    icon: "wand.and.stars",
                    title: "先输入一段文字",
                    body: "润色/精简在本地完成，不上传")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading,
                               spacing: 8) {
                        toolRow("润色 · 本地规则",
                                TextTools.polish(source))
                        toolRow("精简 · 本地规则",
                                TextTools.condense(source))
                        if let translated =
                            TextTools.translate(source) {
                            toolRow("翻译 · 本地词典",
                                    translated)
                        } else {
                            toolRow("翻译 · 未接入在线翻译",
                                    nil)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func toolRow(_ title: String,
                         _ result: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KBColor.secondary)
            if let result, !result.isEmpty {
                Button {
                    haptic()
                    actions.insert(result)
                } label: {
                    Text(result)
                        .font(.subheadline)
                        .foregroundStyle(KBColor.text)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            KBColor.keyWhite,
                            in: RoundedRectangle(
                                cornerRadius: 14,
                                style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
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
                .font(.system(size: 17, weight: .medium,
                              design: .rounded))
                .foregroundStyle(longPressed ? Color.white
                                 : textColor)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
            Text(digit)
                .font(.system(size: 9, weight: .medium))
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
    /// 上滑清除组字（不删输入框已有文字）。
    var onSwipeUp: (() -> Void)? = nil
    /// 下滑删一词。
    var onSwipeDown: (() -> Void)? = nil

    @State private var timer: Timer?
    @State private var pressing = false
    @State private var repeatCount = 0
    @State private var swipedUp = false
    @State private var swipedDown = false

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
                .onChanged { value in
                    if value.translation.height < -26,
                       !swipedUp, let onSwipeUp {
                        swipedUp = true
                        timer?.invalidate()
                        timer = nil
                        onSwipeUp()
                        return
                    }
                    if value.translation.height > 26,
                       !swipedDown, let onSwipeDown {
                        swipedDown = true
                        timer?.invalidate()
                        timer = nil
                        onSwipeDown()
                        return
                    }
                    guard !pressing else { return }
                    pressing = true
                    repeatCount = 0
                    onDelete()
                    scheduleRepeat(after: 0.45)
                }
                .onEnded { _ in
                    pressing = false
                    swipedUp = false
                    swipedDown = false
                    timer?.invalidate()
                    timer = nil
                })
            .accessibilityLabel("删除，上滑清除组字，下滑删一词")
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

/// 左字符键：点按上屏，下滑直达自定义快捷符号。
struct PunctKeyView: View {
    var text: String
    var onTap: () -> Void
    var onSwipeDown: () -> Void

    @State private var pressing = false
    @State private var swiped = false

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(KBColor.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KBColor.keyGray,
                        in: RoundedRectangle(
                            cornerRadius: 10,
                            style: .continuous))
            .scaleEffect(pressing ? 0.94 : 1)
            .opacity(pressing ? 0.75 : 1)
            .animation(.spring(response: 0.22,
                               dampingFraction: 0.72),
                       value: pressing)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    pressing = true
                    if value.translation.height > 26,
                       !swiped {
                        swiped = true
                        onSwipeDown()
                    }
                }
                .onEnded { _ in
                    pressing = false
                    if !swiped { onTap() }
                    swiped = false
                })
            .accessibilityLabel("\(text)，下滑自定义符号")
            .accessibilityAddTraits(.isButton)
    }
}

/// 符号键：点按上屏，长按增删自定义快捷
/// （自定义的带浅绿底，一眼能分）。
struct SymbolKeyView: View {
    var text: String
    var isCustom: Bool
    var onTap: () -> Void
    var onLongPress: () -> Void

    @State private var pressing = false
    @State private var longPressed = false
    @State private var timer: Timer?

    var body: some View {
        Text(text)
            .font(.system(size: 19, design: .rounded))
            .foregroundStyle(KBColor.text)
            .frame(maxWidth: .infinity,
                   maxHeight: .infinity)
            .background(isCustom
                        ? KBColor.accent.opacity(0.16)
                        : KBColor.keyWhite,
                        in: RoundedRectangle(
                            cornerRadius: 10,
                            style: .continuous))
            .shadow(color: .black.opacity(0.07),
                    radius: 1, y: 1)
            .scaleEffect(pressing ? 0.94 : 1)
            .animation(.spring(response: 0.22,
                               dampingFraction: 0.72),
                       value: pressing)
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
                        onLongPress()
                    }
                }
                .onEnded { _ in
                    timer?.invalidate()
                    timer = nil
                    pressing = false
                    if !longPressed { onTap() }
                    longPressed = false
                })
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isButton)
    }
}

/// 空格键（微信式）：中间麦克风图标；短按 = 空格/
/// 选首候选，长按 0.3s 开始录音松手上屏，
/// 左右滑动移动光标（每滑约 12pt 移一字，
/// 滑过阈值后不再触发点按/长按语音）。
struct SpaceKeyView: View {
    var fill: Color
    var textColor: Color
    var listening: Bool
    var onTap: () -> Void
    var onLongPressStart: () -> Void
    var onLongPressEnd: () -> Void
    var onSwipeUpCancel: (() -> Void)? = nil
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
                        withTimeInterval: 0.30,
                        repeats: false) { _ in
                        // 已滑动移光标就不再触发语音。
                        guard !cursorMoved else { return }
                        longPressed = true
                        onLongPressStart()
                    }
                }
                // 长按录音中上滑撤回。
                if longPressed,
                   value.translation.height < -40 {
                    longPressed = false
                    timer?.invalidate()
                    timer = nil
                    onSwipeUpCancel?()
                    return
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
