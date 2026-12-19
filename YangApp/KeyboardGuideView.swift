import SwiftUI
import UIKit
import AVFoundation
import Speech

/// YANG 键盘启用引导（设置 → YANG 键盘）。
/// 键盘扩展不能自己启用，必须用户在系统设置里添加；
/// 这里把步骤、完全访问的用途、语音授权和试打框
/// 放在一页，照着点即可。
struct KeyboardGuideView: View {
    @State private var testText = ""
    @State private var voiceStatus = ""
    @State private var requestingVoice = false
    @State private var diagCopied = false
    @ObservedObject private var voiceModels = VoiceModelStore.shared

    var body: some View {
        ZStack {
            YangBackground()
            ScrollView {
                LazyVStack(alignment: .leading,
                           spacing: YangLayout.sectionGap) {
                    stepsCard
                    voiceCard
                    voiceModelCard
                    testCard
                    diagnosticsCard
                    featuresCard
                }
                .yangPageColumn()
                .padding(.top, 8)
            }
            .scrollIndicators(.hidden)
        }
        .foregroundStyle(YangTheme.text)
        .tint(YangTheme.accent)
        .navigationTitle("YANG 键盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            refreshVoiceStatus()
            voiceModels.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshVoiceStatus()
        }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("启用步骤")
            VStack(alignment: .leading, spacing: 12) {
                stepRow(1, "打开系统「设置」→ 通用 → 键盘 → 键盘")
                stepRow(2, "点「添加新键盘…」，在第三方键盘里选「YANG键盘」")
                stepRow(3, "回到键盘列表点「YANG键盘」，打开「允许完全访问」")
                stepRow(4, "任意输入框长按地球键，切换到 YANG 键盘")
                Text("完全访问用来读剪贴板、震动反馈和语音输入；内容只存在本机，不上传。不开也能正常打字（九宫格/26键/英文都不需要），只是这三样不可用。")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                Button {
                    if let url = URL(
                        string: UIApplication
                            .openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("打开系统设置")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(YangTheme.accent,
                                    in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .yangGroupedCard()
        }
    }

    private func stepRow(_ number: Int,
                         _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(YangTheme.onAccent)
                .frame(width: 22, height: 22)
                .background(YangTheme.accent, in: Circle())
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var voiceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("语音输入")
            VStack(alignment: .leading, spacing: 12) {
                Text("键盘里的语音需要 YANG 先拿到麦克风和语音识别授权，在这里一次授完。键盘里长按空格键录音、松手自动上屏，也可以点工具栏麦克风。离线模型推理引擎未接入前走系统语音识别。")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                if !voiceStatus.isEmpty {
                    Text(voiceStatus)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(YangTheme.accent)
                }
                Button {
                    requestVoiceAuthorization()
                } label: {
                    HStack {
                        Image(systemName: "mic.fill")
                        Text(requestingVoice
                             ? "正在请求授权…" : "语音授权")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(YangTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(YangTheme.accent,
                                in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(requestingVoice)
            }
            .yangGroupedCard()
        }
    }

    private func refreshVoiceStatus() {
        let speech = SFSpeechRecognizer.authorizationStatus()
        let mic = AVAudioSession.sharedInstance().recordPermission
        if speech == .authorized && mic == .granted {
            voiceStatus = "已授权，键盘里点麦克风即可说话"
        } else if speech == .denied || mic == .denied {
            voiceStatus = "已被拒绝：系统设置 → YANG → 打开麦克风与语音识别"
        } else {
            voiceStatus = "尚未授权"
        }
    }

    private func requestVoiceAuthorization() {
        requestingVoice = true
        SFSpeechRecognizer.requestAuthorization { _ in
            AVAudioSession.sharedInstance()
                .requestRecordPermission { _ in
                    DispatchQueue.main.async {
                        requestingVoice = false
                        refreshVoiceStatus()
                    }
                }
        }
    }

    /// 离线语音模型：按需下载（不占安装包），二选一。
    /// 未下载/引擎未接入时键盘语音走系统识别兜底，
    /// 这里如实显示当前实际走哪条路。
    private var voiceModelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("离线语音模型")
            VStack(alignment: .leading, spacing: 14) {
                Text("模型按需下载，不塞进安装包。下载后存在本机共享容器，键盘直接读；不用可随时删除。当前：\(voiceModels.engineDescription)。")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                ForEach(VoiceModelSpec.all) { spec in
                    voiceModelRow(spec)
                }
                if !voiceModels.message.isEmpty {
                    Text(voiceModels.message)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(YangTheme.accent)
                }
                Text("本机可用空间 \(VoiceModelStore.formatBytes(voiceModels.freeBytes())) · 下载会先查空间、下载后做 SHA-256 校验，损坏自动丢弃。")
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
            }
            .yangGroupedCard()
        }
    }

    private func voiceModelRow(_ spec: VoiceModelSpec) -> some View {
        let state = voiceModels.state(spec.id)
        let selected = voiceModels.selectedID == spec.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    voiceModels.select(spec.id)
                } label: {
                    Image(systemName: selected
                          ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected
                            ? YangTheme.accent
                            : YangTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选用\(spec.title)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(spec.title)
                        .font(.subheadline.weight(.semibold))
                    Text("\(spec.tagline) · \(spec.detail)")
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                }
                Spacer()
                Text(voiceModelStateText(spec, state))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state == .ready
                        ? YangTheme.accent : YangTheme.secondary)
            }
            if case .downloading(let progress) = state {
                ProgressView(value: progress)
                    .tint(YangTheme.accent)
            }
            HStack(spacing: 8) {
                switch state {
                case .notDownloaded, .failed:
                    modelButton("下载", prominent: true) {
                        voiceModels.download(spec.id)
                    }
                case .downloading:
                    modelButton("取消下载", prominent: false) {
                        voiceModels.cancelDownload(spec.id)
                    }
                case .verifying:
                    modelButton("校验中…", prominent: false) {}
                        .disabled(true)
                case .ready:
                    if !selected {
                        modelButton("选用", prominent: true) {
                            voiceModels.select(spec.id)
                        }
                    }
                    modelButton("校验", prominent: false) {
                        voiceModels.verify(spec.id)
                    }
                    modelButton("删除", prominent: false) {
                        voiceModels.delete(spec.id)
                    }
                }
                Spacer()
            }
        }
        .padding(12)
        .background(YangTheme.cardFill,
                    in: RoundedRectangle(
                        cornerRadius: YangLayout.radiusRow,
                        style: .continuous))
    }

    private func voiceModelStateText(
        _ spec: VoiceModelSpec,
        _ state: VoiceModelState) -> String {
        switch state {
        case .notDownloaded: return "未下载"
        case .downloading(let progress):
            return "下载中 \(Int(progress * 100))%"
        case .verifying: return "校验中"
        case .ready:
            return "已就绪 · \(VoiceModelStore.formatBytes(voiceModels.usedBytes(spec.id)))"
        case .failed: return "失败，可重试"
        }
    }

    private func modelButton(_ title: String,
                             prominent: Bool,
                             action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(prominent
                    ? YangTheme.onAccent : YangTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(prominent
                    ? YangTheme.accent
                    : YangTheme.aurora.opacity(0.55),
                    in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var testCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("试打")
            VStack(alignment: .leading, spacing: 10) {
                TextField("点这里，长按地球键切到 YANG 键盘试打",
                          text: $testText, axis: .vertical)
                    .lineLimit(2...4)
                    .padding(12)
                    .background(YangTheme.cardFill,
                                in: RoundedRectangle(
                                    cornerRadius: YangLayout.radiusRow,
                                    style: .continuous))
                Text("默认九宫格：按数字键组拼音，点候选或空格上屏，重输清组合串。左上角展开功能面板，可切 26 键/英文、定制工具栏；长按空格语音输入。")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
            }
            .yangGroupedCard()
        }
    }

    private var diagnosticsText: String {
        let defaults = UserDefaults(
            suiteName: "group.com.yang.workbench")
            ?? .standard
        let items: [(String, String)] = [
            ("correctionShown", "纠错候选出现"),
            ("correctionPicked", "纠错候选选用"),
            ("voicePartial", "语音实时识别"),
            ("voiceCorrected", "语音自动修正"),
            ("panelPage", "工具面板翻页"),
            ("associationTap", "联想词选用"),
        ]
        return items.map {
            "\($0.1)：\(defaults.integer(forKey: "yang-kb-diag-" + $0.0))"
        }.joined(separator: "\n")
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("键盘诊断")
            VStack(alignment: .leading, spacing: 10) {
                Text(diagnosticsText)
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                Button {
                    UIPasteboard.general.string =
                        "YANG键盘诊断\n" + diagnosticsText
                    diagCopied = true
                } label: {
                    Text(diagCopied ? "已复制" : "复制诊断")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(YangTheme.accent,
                                    in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .yangGroupedCard()
        }
    }

    private var featuresCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("键盘里有什么")
            VStack(alignment: .leading, spacing: 10) {
                featureRow("grid", "默认九宫格，可切 26 键拼音/英文，数字符号齐全")
                featureRow("chevron.up.circle", "左上展开两页功能面板，左右滑翻页")
                featureRow("wand.and.stars", "本地纠错与联想：近音/邻键纠正、常用词优先")
                featureRow("face.smiling", "表情面板")
                featureRow("doc.on.clipboard",
                           "剪贴板历史（需完全访问）")
                featureRow("text.bubble",
                           "常用语：门店话术 + 自己存的")
                featureRow("pencil.and.scribble",
                           "手写找字：写一写按笔画数找，或敲拼音查")
                featureRow("mic.fill",
                           "语音：实时显示、自动修正、一键改字上屏")
                featureRow("slider.horizontal.3",
                           "键盘高度、单手靠左/靠右、悬浮样式")
            }
            .yangGroupedCard()
        }
    }

    private func featureRow(_ symbol: String,
                            _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(YangTheme.accent)
                .frame(width: 30, height: 30)
                .background(YangTheme.aurora.opacity(0.55),
                            in: RoundedRectangle(
                                cornerRadius: 9,
                                style: .continuous))
            Text(text)
                .font(.subheadline)
            Spacer()
        }
    }
}
