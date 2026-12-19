import SwiftUI
import UIKit

/// YANG 键盘（设置 → YANG 键盘）。
/// 一页只留三件事：去系统设置添加键盘、推荐的
/// 语音模型、试打。没有步骤说明、没有授权按钮、
/// 没有功能清单——权限在真正用到时由系统弹窗，
/// 键盘里有什么打开键盘就看得见。
struct KeyboardGuideView: View {
    @State private var testText = ""
    @State private var diagCopied = false
    @ObservedObject private var voiceModels = VoiceModelStore.shared

    /// 只推一个模型：Zipformer 极速（27 MB、边说
    /// 边出字）。已经下过 SenseVoice 的就显示那个，
    /// 不让人白下，也不给二选一的大框。
    private var modelSpec: VoiceModelSpec {
        if voiceModels.isReady(.zipformer)
            || isBusy(.zipformer)
            || !voiceModels.isReady(.senseVoice) {
            return .zipformer
        }
        return .senseVoice
    }

    private func isBusy(_ id: VoiceModelID) -> Bool {
        switch voiceModels.state(id) {
        case .downloading, .verifying: return true
        default: return false
        }
    }

    var body: some View {
        ZStack {
            YangBackground()
            ScrollView {
                LazyVStack(alignment: .leading,
                           spacing: YangLayout.sectionGap) {
                    mainCard
                    testCard
                    footer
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
        .onAppear { voiceModels.refresh() }
    }

    // MARK: - 主卡：系统设置 + 语音模型

    private var mainCard: some View {
        VStack(spacing: 0) {
            Button {
                if let url = URL(
                    string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                row(icon: "keyboard.fill",
                    title: "YANG 键盘",
                    subtitle: nil) {
                    HStack(spacing: 4) {
                        Text("打开系统设置")
                            .font(.subheadline)
                            .foregroundStyle(YangTheme.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                YangTheme.secondary.opacity(0.7))
                    }
                }
            }
            .buttonStyle(.plain)

            divider
            modelRow
        }
        .yangGroupedCard()
    }

    private var divider: some View {
        Rectangle()
            .fill(YangTheme.secondary.opacity(0.14))
            .frame(height: 0.5)
            .padding(.leading, 54)
    }

    private var modelRow: some View {
        let spec = modelSpec
        let state = voiceModels.state(spec.id)
        return VStack(alignment: .leading, spacing: 6) {
            row(icon: "mic.fill",
                title: "语音模型",
                subtitle: modelSubtitle(spec, state)) {
                modelAction(spec, state)
            }
            if case .downloading(let progress) = state {
                ProgressView(value: progress)
                    .tint(YangTheme.accent)
                    .padding(.leading, 54)
            }
            if case .failed(let reason) = state {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 54)
            }
        }
    }

    private func modelSubtitle(_ spec: VoiceModelSpec,
                               _ state: VoiceModelState) -> String {
        let size = VoiceModelStore.formatBytes(spec.approxBytes)
        switch state {
        case .ready:
            return "\(spec.title) · \(size) · 已就绪"
        case .downloading(let progress):
            return "下载中 \(Int(progress * 100))%"
        case .verifying:
            return "校验中…"
        case .notDownloaded, .failed:
            return "推荐 \(spec.title) · \(size)"
        }
    }

    @ViewBuilder
    private func modelAction(_ spec: VoiceModelSpec,
                             _ state: VoiceModelState) -> some View {
        switch state {
        case .notDownloaded, .failed:
            capsuleButton("下载", prominent: true) {
                voiceModels.download(spec.id)
            }
        case .downloading:
            capsuleButton("取消", prominent: false) {
                voiceModels.cancelDownload(spec.id)
            }
        case .verifying:
            EmptyView()
        case .ready:
            capsuleButton("删除", prominent: false) {
                voiceModels.delete(spec.id)
            }
        }
    }

    private func capsuleButton(_ title: String,
                               prominent: Bool,
                               action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(prominent
                    ? YangTheme.onAccent : YangTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(prominent
                    ? YangTheme.accent
                    : YangTheme.aurora.opacity(0.55),
                    in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func row<Trailing: View>(
        icon: String,
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(YangTheme.accent)
                .frame(width: 34, height: 34)
                .background(YangTheme.aurora.opacity(0.55),
                            in: RoundedRectangle(
                                cornerRadius: 10,
                                style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                }
            }
            Spacer()
            trailing()
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    // MARK: - 试打

    private var testCard: some View {
        TextField("试打", text: $testText, axis: .vertical)
            .lineLimit(2...4)
            .padding(14)
            .yangGroupedCard()
    }

    // MARK: - 页脚

    private var footer: some View {
        HStack(spacing: 6) {
            Text("YANG 键盘 7.2")
            Text("·")
            Button(diagCopied ? "已复制" : "复制诊断") {
                UIPasteboard.general.string =
                    "YANG键盘诊断\n" + diagnosticsText
                diagCopied = true
            }
            .buttonStyle(.plain)
            .foregroundStyle(YangTheme.accent)
        }
        .font(.caption)
        .foregroundStyle(YangTheme.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private var diagnosticsText: String {
        let defaults = UserDefaults(
            suiteName: "group.com.yang.workbench")
            ?? .standard
        let items: [(String, String)] = [
            ("voicePartial", "语音实时识别"),
            ("voiceCorrected", "语音自动修正"),
            ("panelPage", "工具面板翻页"),
            ("associationTap", "联想词选用"),
        ]
        return items.map {
            "\($0.1)：\(defaults.integer(forKey: "yang-kb-diag-" + $0.0))"
        }.joined(separator: "\n")
    }
}
