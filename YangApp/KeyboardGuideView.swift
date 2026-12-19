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

    var body: some View {
        ZStack {
            YangBackground()
            ScrollView {
                LazyVStack(alignment: .leading,
                           spacing: YangLayout.sectionGap) {
                    stepsCard
                    voiceCard
                    testCard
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
        .onAppear { refreshVoiceStatus() }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("启用步骤")
            VStack(alignment: .leading, spacing: 12) {
                stepRow(1, "打开系统「设置」→ 通用 → 键盘 → 键盘")
                stepRow(2, "点「添加新键盘…」，在第三方键盘里选「YANG键盘」")
                stepRow(3, "回到键盘列表点「YANG键盘」，打开「允许完全访问」")
                stepRow(4, "任意输入框长按地球键，切换到 YANG 键盘")
                Text("完全访问用来读剪贴板、震动反馈和语音输入；内容只存在本机，不上传。不开也能打字，只是这三样不可用。")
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
                Text("键盘里的语音需要 YANG 先拿到麦克风和语音识别授权，在这里一次授完。也可以切回系统键盘用系统听写（麦克风键）。")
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
                Text("工具栏最左边一排可直接跳 YANG 主页、远程、网盘、荣耀、记账。")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
            }
            .yangGroupedCard()
        }
    }

    private var featuresCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            YangSectionTitle("键盘里有什么")
            VStack(alignment: .leading, spacing: 10) {
                featureRow("keyboard", "拼音候选、英文、数字符号")
                featureRow("face.smiling", "表情面板")
                featureRow("doc.on.clipboard",
                           "剪贴板历史（需完全访问）")
                featureRow("text.bubble",
                           "常用语：门店话术 + 自己存的")
                featureRow("pencil.and.scribble",
                           "手写找字：写一写按笔画数找，或敲拼音查")
                featureRow("mic.fill", "语音输入")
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
