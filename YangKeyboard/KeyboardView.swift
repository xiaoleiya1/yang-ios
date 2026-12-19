import SwiftUI
import UIKit

/// YANG 键盘主界面：液态玻璃（渐变底 + 半透明键帽，
/// 工具栏胶囊走 YangTheme 玻璃），简约高级、不堆字。
/// 面板：拼音 / 英文 / 数字符号 / 表情 / 剪贴板 /
/// 常用语 / 手写找字 / 语音 / 键盘设置（高度、单手、
/// 悬浮样式）。工具栏专属跳转 yang:// 深链回主 App。
///
/// 平台边界（如实）：iOS 不允许第三方键盘真·自由悬浮
/// 拖动（位置由系统定），「悬浮」是紧凑浮动布局——
/// 窄幅圆角玻璃卡 + 留边；单手模式同理靠左/靠右收窄。

enum KBMode: Equatable {
    case pinyin, english, numbers, emoji, clipboard
    case phrases, handwriting, voice, settings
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

/// 键盘设置，存 App Group 与主 App 共享
/// （主 App 引导页可读；无完全访问时退回标准 defaults）。
final class KBSettings: ObservableObject {
    static let suite = "group.com.yang.workbench"
    private let defaults: UserDefaults

    @Published var height: Double {
        didSet { defaults.set(height, forKey: "yang-kb-height") }
    }
    @Published var oneHand: KBOneHand {
        didSet { defaults.set(oneHand.rawValue, forKey: "yang-kb-onehand") }
    }
    @Published var floating: Bool {
        didSet { defaults.set(floating, forKey: "yang-kb-floating") }
    }

    init() {
        defaults = UserDefaults(suiteName: Self.suite) ?? .standard
        let h = defaults.double(forKey: "yang-kb-height")
        height = h >= 250 && h <= 390 ? h : 308
        oneHand = KBOneHand(
            rawValue: defaults.string(forKey: "yang-kb-onehand") ?? "")
            ?? .none
        floating = defaults.bool(forKey: "yang-kb-floating")
    }

    static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: suite) ?? .standard
    }
}

/// 视图 → 控制器动作（插入/删除/切键盘/开深链/改高度）。
struct KBActions {
    var insert: (String) -> Void
    var deleteBackward: () -> Void
    var nextKeyboard: () -> Void
    var openURL: (String) -> Void
    var setHeight: (Double) -> Void
    var hasFullAccess: Bool
    var needsSwitchKey: Bool
    var returnLabel: String
}

struct KeyboardView: View {
    @ObservedObject var settings: KBSettings
    @StateObject private var voice = VoiceInput()
    @ObservedObject private var voiceModels = VoiceModelStore.shared
    var actions: KBActions

    @State private var mode: KBMode = .pinyin
    @State private var composition = ""
    @State private var englishWord = ""
    @State private var shifted = false
    @State private var symbolPage = 0
    @State private var emojiCategory = 0
    @State private var clipItems: [String] = []
    @State private var customPhrases: [String] = []
    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var lookupPinyin = ""

    private var candidates: [String] {
        mode == .english
            ? PinyinLexicon.englishCandidates(for: englishWord)
            : PinyinLexicon.candidates(for: composition)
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
                Color.clear
                VStack(spacing: 4) {
                    toolbar
                    candidateBar
                    panel
                }
                .padding(.horizontal, settings.floating ? 10 : 6)
                .padding(.vertical, settings.floating ? 8 : 4)
                .frame(width: contentW,
                       height: CGFloat(settings.height))
                .background(keyboardBackground)
                .clipShape(RoundedRectangle(
                    cornerRadius: settings.floating ? 28 : 0,
                    style: .continuous))
                .shadow(color: settings.floating
                        ? YangTheme.sky.opacity(0.25) : .clear,
                        radius: 16, y: 4)
                .padding(.horizontal, settings.floating ? 8 : 0)
            }
            .frame(width: totalW,
                   height: CGFloat(settings.height))
        }
        .frame(height: CGFloat(settings.height))
        .onAppear { loadCustomPhrases() }
        .onDisappear { voice.stop() }
    }

    private var keyboardBackground: some View {
        LinearGradient(
            colors: [YangTheme.background,
                     YangTheme.backgroundMid,
                     YangTheme.backgroundEnd],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // MARK: - 工具栏（专属跳转 + 面板入口）

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                YangMark(size: 22)
                    .padding(.trailing, 2)
                toolButton("house.fill", "主页") {
                    actions.openURL("yang://home")
                }
                toolButton("display", "远程") {
                    actions.openURL("yang://remote")
                }
                toolButton("externaldrive.fill", "网盘") {
                    actions.openURL("yang://drive")
                }
                toolButton("storefront.fill", "荣耀") {
                    actions.openURL("yang://honor")
                }
                toolButton("yensign.circle.fill", "记账") {
                    actions.openURL("yang://accounting")
                }
                Divider().frame(height: 20)
                toolButton("doc.on.clipboard", "剪贴板",
                           active: mode == .clipboard) {
                    togglePanel(.clipboard)
                    loadClipboard()
                }
                toolButton("text.bubble", "常用语",
                           active: mode == .phrases) {
                    togglePanel(.phrases)
                }
                toolButton("face.smiling", "表情",
                           active: mode == .emoji) {
                    togglePanel(.emoji)
                }
                toolButton("pencil.and.scribble", "手写找字",
                           active: mode == .handwriting) {
                    togglePanel(.handwriting)
                }
                toolButton("mic.fill", "语音",
                           active: mode == .voice) {
                    togglePanel(.voice)
                }
                toolButton("slider.horizontal.3", "键盘设置",
                           active: mode == .settings) {
                    togglePanel(.settings)
                }
                if actions.needsSwitchKey {
                    toolButton("globe", "切换键盘") {
                        actions.nextKeyboard()
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
        .glassCapsule()
        .frame(height: 38)
    }

    private func toolButton(_ symbol: String, _ label: String,
                            active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? YangTheme.onAccent
                                 : YangTheme.accentSky)
                .frame(width: 36, height: 30)
                .background(active ? YangTheme.accent : Color.clear,
                            in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func togglePanel(_ panel: KBMode) {
        // 离开语音面板（或关掉它）就停录音。
        if panel != .voice || mode == .voice { voice.stop() }
        mode = mode == panel ? .pinyin : panel
    }

    // MARK: - 候选栏

    @ViewBuilder
    private var candidateBar: some View {
        HStack(spacing: 6) {
            if mode == .pinyin || mode == .english {
                let typed = mode == .english
                    ? englishWord : composition
                if !typed.isEmpty {
                    Text(typed)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(YangTheme.aurora.opacity(0.6),
                                    in: Capsule())
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(candidates, id: \.self) { cand in
                            Button {
                                pickCandidate(cand)
                            } label: {
                                Text(cand)
                                    .font(.body)
                                    .foregroundStyle(YangTheme.text)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        YangTheme.cardFill,
                                        in: RoundedRectangle(
                                            cornerRadius: 10,
                                            style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        if candidates.isEmpty && typed.isEmpty {
                            Text(mode == .pinyin
                                 ? "拼音输入 · 工具栏可跳 YANG 各页"
                                 : "English")
                                .font(.footnote)
                                .foregroundStyle(YangTheme.secondary)
                        }
                    }
                }
            } else {
                Text(panelTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(YangTheme.text)
                Spacer()
                Button("返回键盘") { mode = .pinyin }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(YangTheme.accent)
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 4)
    }

    private var panelTitle: String {
        switch mode {
        case .numbers: return "数字符号"
        case .emoji: return "表情"
        case .clipboard: return "剪贴板"
        case .phrases: return "常用语"
        case .handwriting: return "手写找字"
        case .voice: return "语音输入"
        case .settings: return "键盘设置"
        case .pinyin, .english: return ""
        }
    }

    private func pickCandidate(_ cand: String) {
        if mode == .english {
            // 英文联想：先删已敲前缀再插入整词 + 空格。
            for _ in englishWord { actions.deleteBackward() }
            actions.insert(cand + " ")
            englishWord = ""
        } else {
            actions.insert(cand)
            composition = ""
        }
        haptic()
    }

    private func haptic() {
        guard actions.hasFullAccess else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - 面板分发

    @ViewBuilder
    private var panel: some View {
        switch mode {
        case .pinyin, .english: letterKeys
        case .numbers: numberKeys
        case .emoji: emojiPanel
        case .clipboard: clipboardPanel
        case .phrases: phrasesPanel
        case .handwriting: handwritingPanel
        case .voice: voicePanel
        case .settings: settingsPanel
        }
    }

    private var keyHeight: CGFloat {
        // 工具栏 38 + 候选 36 + 间距，余下四行键。
        max(36, (CGFloat(settings.height) - 92) / 4 - 6)
    }

    // MARK: - 字母键盘（拼音 / 英文）

    private var letterKeys: some View {
        VStack(spacing: 6) {
            keyRow(Array("qwertyuiop"))
            keyRow(Array("asdfghjkl"))
                .padding(.horizontal, 14)
            HStack(spacing: 5) {
                if mode == .english {
                    funcKey(symbol: shifted
                            ? "shift.fill" : "shift",
                            width: 44, active: shifted) {
                        shifted.toggle()
                    }
                } else {
                    funcKey(text: "中", width: 44, active: true) {
                        mode = .english
                    }
                }
                ForEach(Array("zxcvbnm"), id: \.self) { ch in
                    letterKey(ch)
                }
                deleteKey(width: 44)
            }
            bottomRow
        }
    }

    private func keyRow(_ letters: [Character]) -> some View {
        HStack(spacing: 5) {
            ForEach(letters, id: \.self) { letterKey($0) }
        }
    }

    private func letterKey(_ ch: Character) -> some View {
        let label = mode == .english && shifted
            ? String(ch).uppercased() : String(ch)
        return Button {
            tapLetter(ch)
        } label: {
            Text(label)
                .font(.system(size: 21, weight: .regular,
                              design: .rounded))
                .foregroundStyle(YangTheme.text)
                .frame(maxWidth: .infinity)
                .frame(height: keyHeight)
                .background(keyFill, in: RoundedRectangle(
                    cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.06),
                        radius: 1, y: 1)
        }
        .buttonStyle(KBKeyButtonStyle())
    }

    private var keyFill: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.14)
                : UIColor.white.withAlphaComponent(0.72)
        })
    }

    private var funcFill: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.07)
                : UIColor.white.withAlphaComponent(0.38)
        })
    }

    private func tapLetter(_ ch: Character) {
        haptic()
        if mode == .pinyin {
            composition.append(ch)
        } else {
            let s = shifted ? String(ch).uppercased() : String(ch)
            actions.insert(s)
            englishWord += String(ch)
            if shifted { shifted = false }
        }
    }

    private func funcKey(text: String? = nil,
                         symbol: String? = nil,
                         width: CGFloat? = nil,
                         active: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                } else {
                    Text(text ?? "")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(active ? YangTheme.onAccent
                             : YangTheme.text)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(height: keyHeight)
            .background(active ? YangTheme.accent : funcFill,
                        in: RoundedRectangle(
                            cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(KBKeyButtonStyle())
    }

    /// 删除键：点按删一字，长按连删。
    private func deleteKey(width: CGFloat) -> some View {
        DeleteKeyView(width: width, height: keyHeight,
                      fill: funcFill,
                      textColor: YangTheme.text) {
            tapDelete()
        }
    }

    private func tapDelete() {
        haptic()
        if mode == .pinyin && !composition.isEmpty {
            composition.removeLast()
        } else {
            actions.deleteBackward()
            if mode == .english && !englishWord.isEmpty {
                englishWord.removeLast()
            }
        }
    }

    private var bottomRow: some View {
        HStack(spacing: 5) {
            funcKey(text: "123", width: 52) { mode = .numbers }
            funcKey(text: mode == .pinyin ? "EN" : "中",
                    width: 52) {
                mode = mode == .pinyin ? .english : .pinyin
                composition = ""
                englishWord = ""
            }
            Button {
                tapSpace()
            } label: {
                Text(mode == .pinyin ? "空格" : "space")
                    .font(.system(size: 15))
                    .foregroundStyle(YangTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: keyHeight)
                    .background(keyFill, in: RoundedRectangle(
                        cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.06),
                            radius: 1, y: 1)
            }
            .buttonStyle(KBKeyButtonStyle())
            funcKey(text: mode == .pinyin
                    ? "，" : ",", width: 44) {
                insertPunctuation(mode == .pinyin ? "，" : ",")
            }
            funcKey(text: actions.returnLabel, width: 64,
                    active: true) {
                composition = ""
                englishWord = ""
                actions.insert("\n")
            }
        }
    }

    private func tapSpace() {
        haptic()
        if mode == .pinyin, let first = candidates.first {
            pickCandidate(first)
        } else {
            if mode == .pinyin && !composition.isEmpty {
                actions.insert(composition)
                composition = ""
            }
            actions.insert(" ")
            englishWord = ""
        }
    }

    private func insertPunctuation(_ s: String) {
        if mode == .pinyin && !composition.isEmpty {
            if let first = candidates.first {
                actions.insert(first)
            } else {
                actions.insert(composition)
            }
            composition = ""
        }
        actions.insert(s)
        englishWord = ""
    }

    // MARK: - 数字符号

    private var numberKeys: some View {
        let pages: [[String]] = [
            ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
            ["-", "/", "：", "；", "（", "）", "¥", "＆", "＠", "＂"],
            ["。", "，", "、", "？", "！", "…", "·", "～", "《", "》"],
        ]
        let symbols = ["【", "】", "｛", "｝", "＃", "％",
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
                }
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(
                        .flexible(), spacing: 5), count: 8),
                    spacing: 5) {
                    ForEach(symbols, id: \.self) { s in
symbolKey(s)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                funcKey(text: symbolPage == 0 ? "#+=" : "123",
                        width: 52) {
                    symbolPage = symbolPage == 0 ? 1 : 0
                }
                funcKey(text: "拼音", width: 52) { mode = .pinyin }
                Button {
                    actions.insert(" ")
                } label: {
                    Text("空格")
                        .font(.system(size: 15))
                        .foregroundStyle(YangTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: keyHeight)
                        .background(keyFill, in: RoundedRectangle(
                            cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(KBKeyButtonStyle())
                deleteKey(width: 52)
                funcKey(text: actions.returnLabel, width: 64,
                        active: true) {
                    actions.insert("\n")
                }
            }
        }
    }

    private func symbolKey(_ s: String) -> some View {
        Button {
            haptic()
            actions.insert(s)
        } label: {
            Text(s)
                .font(.system(size: 19, design: .rounded))
                .foregroundStyle(YangTheme.text)
                .frame(maxWidth: .infinity)
                .frame(height: keyHeight)
                .background(keyFill, in: RoundedRectangle(
                    cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.06),
                        radius: 1, y: 1)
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
                    Button(categories[i].0) { emojiCategory = i }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(emojiCategory == i
                            ? YangTheme.onAccent : YangTheme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(emojiCategory == i
                            ? YangTheme.accent : funcFill,
                            in: Capsule())
                        .buttonStyle(.plain)
                }
                Spacer()
                Button {
                    actions.deleteBackward()
                } label: {
                    Image(systemName: "delete.left")
                        .foregroundStyle(YangTheme.text)
                        .frame(width: 40, height: 28)
                        .background(funcFill, in: Capsule())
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
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                        }
                        .buttonStyle(KBKeyButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - 剪贴板（需完全访问）

    private var clipboardPanel: some View {
        Group {
            if !actions.hasFullAccess {
                panelNotice(
                    icon: "lock.fill",
                    title: "剪贴板需要「允许完全访问」",
                    body: "系统设置 → 通用 → 键盘 → 键盘 → YANG 键盘 → 打开「允许完全访问」。剪贴内容只存在本机，不上传。")
            } else if clipItems.isEmpty {
                panelNotice(
                    icon: "doc.on.clipboard",
                    title: "剪贴板是空的",
                    body: "复制一段文字后回到这里，点按即可上屏；最近复制过的会留在这里。")
            } else {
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
                                        .foregroundStyle(YangTheme.text)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity,
                                               alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                Button {
                                    addPhrase(item)
                                } label: {
                                    Image(systemName: "text.badge.plus")
                                        .foregroundStyle(YangTheme.accent)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("存为常用语")
                                Button {
                                    removeClip(item)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(YangTheme.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除这条")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(keyFill, in: RoundedRectangle(
                                cornerRadius: 14, style: .continuous))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .onAppear { loadClipboard() }
    }

    private func loadClipboard() {
        guard actions.hasFullAccess else { return }
        let defaults = KBSettings.sharedDefaults()
        var history = defaults.stringArray(
            forKey: "yang-kb-clip-history") ?? []
        if let current = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !current.isEmpty {
            history.removeAll { $0 == current }
            history.insert(current, at: 0)
            history = Array(history.prefix(20))
            defaults.set(history, forKey: "yang-kb-clip-history")
        }
        clipItems = history
    }

    private func removeClip(_ item: String) {
        clipItems.removeAll { $0 == item }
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
        return ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 8) {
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
                                        YangTheme.secondary)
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
                    .foregroundStyle(YangTheme.secondary)
                    .padding(.top, 2)
            }
            .padding(.vertical, 2)
        }
    }

    private func phraseSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(YangTheme.secondary)
            .padding(.leading, 4)
    }

    private func phraseButton(_ p: String) -> some View {
        Button {
            haptic()
            actions.insert(p)
        } label: {
            Text(p)
                .font(.subheadline)
                .foregroundStyle(YangTheme.text)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(keyFill, in: RoundedRectangle(
                    cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func loadCustomPhrases() {
        customPhrases = KBSettings.sharedDefaults()
            .stringArray(forKey: "yang-kb-phrases") ?? []
    }

    private func addPhrase(_ p: String) {
        guard !customPhrases.contains(p) else { return }
        customPhrases.insert(p, at: 0)
        customPhrases = Array(customPhrases.prefix(50))
        KBSettings.sharedDefaults().set(
            customPhrases, forKey: "yang-kb-phrases")
    }

    private func removePhrase(_ p: String) {
        customPhrases.removeAll { $0 == p }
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
                        .fill(keyFill)
                    // 米字格辅助线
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
                        .stroke(YangTheme.divider, lineWidth: 1)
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
                                with: .color(YangTheme.accent),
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
                            .foregroundStyle(YangTheme.secondary)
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
                        .foregroundStyle(YangTheme.secondary)
                    if !lookupPinyin.isEmpty {
                        Text(lookupPinyin)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(YangTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(YangTheme.aurora.opacity(0.6),
                                        in: Capsule())
                        Button("清除拼音") { lookupPinyin = "" }
                            .font(.footnote)
                            .foregroundStyle(YangTheme.accent)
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
                                    .foregroundStyle(YangTheme.text)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(
                                        keyFill,
                                        in: RoundedRectangle(
                                            cornerRadius: 10,
                                            style: .continuous))
                            }
                            .buttonStyle(KBKeyButtonStyle())
                        }
                    }
                }
                // 拼音查找小键盘（两行字母）
                VStack(spacing: 4) {
                    ForEach(["qwertyuiop", "asdfghjklzxcvbnm"],
                            id: \.self) { row in
                        HStack(spacing: 3) {
                            ForEach(Array(row), id: \.self) { ch in
                                Button {
                                    lookupPinyin.append(ch)
                                } label: {
                                    Text(String(ch))
                                        .font(.system(size: 13,
                                                      design: .rounded))
                                        .foregroundStyle(YangTheme.text)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 26)
                                        .background(
                                            funcFill,
                                            in: RoundedRectangle(
                                                cornerRadius: 7,
                                                style: .continuous))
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
            .foregroundStyle(YangTheme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(funcFill, in: Capsule())
            .buttonStyle(.plain)
    }

    // MARK: - 语音

    private var voicePanel: some View {
        VStack(spacing: 10) {
            Button {
                voice.toggle()
            } label: {
                Image(systemName: voice.isListening
                      ? "stop.fill" : "mic.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(YangTheme.onAccent)
                    .frame(width: 64, height: 64)
                    .background(
                        voice.isListening
                            ? Color.red : YangTheme.accent,
                        in: Circle())
                    .shadow(color: YangTheme.accent.opacity(0.35),
                            radius: 10, y: 4)
            }
            .buttonStyle(KBKeyButtonStyle())
            .accessibilityLabel(voice.isListening
                                ? "停止语音" : "开始语音")
            if voice.isListening {
                Text("正在听…说完点停止")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.red)
            }
            if !voice.transcript.isEmpty {
                Text(voice.transcript)
                    .font(.body)
                    .foregroundStyle(YangTheme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(keyFill, in: RoundedRectangle(
                        cornerRadius: 14, style: .continuous))
                Button("插入这段话") {
                    actions.insert(voice.transcript)
                    voice.stop()
                    mode = .pinyin
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(YangTheme.onAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(YangTheme.accent, in: Capsule())
                .buttonStyle(.plain)
            }
            if case .denied(let reason) = voice.state {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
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
            // 离线入口状态如实显示：模型未下载或推理
            // 引擎未接入时，上面麦克风走系统语音兜底。
            Text(voiceModels.engineDescription)
                .font(.caption.weight(.semibold))
                .foregroundStyle(YangTheme.accent)
                .multilineTextAlignment(.center)
            Text("离线模型在 YANG 设置 → YANG 键盘按需下载（SenseVoice 约230MB / Zipformer 约27MB）。键盘内识别需完全访问 + YANG 已获麦克风/语音授权。")
                .font(.caption2)
                .foregroundStyle(YangTheme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { voiceModels.refresh() }
    }

    // MARK: - 键盘设置（高度 / 单手 / 悬浮）

    private var settingsPanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("键盘高度")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(Int(settings.height))")
                            .font(.footnote)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    Slider(value: Binding(
                        get: { settings.height },
                        set: { value in
                            settings.height = value
                            actions.setHeight(value)
                        }), in: 258...386, step: 4)
                        .tint(YangTheme.accent)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("单手模式")
                        .font(.subheadline.weight(.semibold))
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
                        Text("紧凑圆角玻璃卡（系统不允许真悬浮拖动）")
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $settings.floating)
                        .labelsHidden()
                        .tint(YangTheme.accent)
                }
                HStack(spacing: 6) {
                    Image(systemName: actions.hasFullAccess
                          ? "checkmark.circle.fill" : "lock.fill")
                        .foregroundStyle(actions.hasFullAccess
                            ? YangTheme.accent : YangTheme.secondary)
                    Text(actions.hasFullAccess
                         ? "完全访问已开启：剪贴板、震动、语音可用"
                         : "完全访问未开启：剪贴板/语音不可用，去系统设置开启")
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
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
                .foregroundStyle(YangTheme.accentSky)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(YangTheme.text)
            Text(body)
                .font(.footnote)
                .foregroundStyle(YangTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 键帽按压反馈：轻微缩放 + 变暗，不做花哨动画。
struct KBKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.08),
                       value: configuration.isPressed)
    }
}

/// 删除键长按连删（Timer 驱动，松手即停）。
struct DeleteKeyView: View {
    var width: CGFloat
    var height: CGFloat
    var fill: Color
    var textColor: Color
    var onDelete: () -> Void

    @State private var timer: Timer?

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(textColor)
            .frame(width: width, height: height)
            .background(fill, in: RoundedRectangle(
                cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { onDelete() }
            .onLongPressGesture(minimumDuration: 0.45,
                                pressing: { pressing in
                if pressing {
                    timer?.invalidate()
                    timer = Timer.scheduledTimer(
                        withTimeInterval: 0.09,
                        repeats: true) { _ in onDelete() }
                } else {
                    timer?.invalidate()
                    timer = nil
                }
            }, perform: {})
            .accessibilityLabel("删除")
            .accessibilityAddTraits(.isButton)
    }
}
