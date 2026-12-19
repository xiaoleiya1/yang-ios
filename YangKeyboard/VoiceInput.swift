import Foundation
import AVFoundation
import Speech

/// 键盘内语音识别。
///
/// 路由：离线模型（VoiceModelStore，SenseVoice/Zipformer
/// 按需下载到 App Group）就绪且 sherpa-onnx 推理运行时
/// 已接入时走离线；其余情况（未下载/引擎未接入）走
/// 系统 SFSpeechRecognizer 兜底，面板如实标注当前
/// 走哪条路。引擎接入点见 VoiceModels.OfflineVoiceEngine。
///
/// 系统兜底实现（SFSpeechRecognizer + AVAudioEngine）：
///
/// 平台事实（写给维护者，也如实告诉用户）：
/// - 键盘扩展要用麦克风，必须「允许完全访问」+ 主 App
///   已获麦克风/语音识别授权（授权弹窗由主 App 触发，
///   扩展里请求可能不弹窗或直接被拒）。
/// - 因此这里是尽力而为：授权齐全时真录音真识别；
///   任一环被拒就停下并给出明确原因，面板同时提供
///   「打开 YANG 授权」与「切系统键盘听写」两条退路，
///   绝不假装在听。
final class VoiceInput: ObservableObject {
    enum State: Equatable {
        case idle
        case listening
        case denied(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""

    private let recognizer = SFSpeechRecognizer(
        locale: Locale(identifier: "zh-CN"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    var isListening: Bool { state == .listening }

    func toggle() {
        if isListening { stop() } else { start() }
    }

    func start() {
        transcript = ""
        guard let recognizer, recognizer.isAvailable else {
            state = .denied("语音识别服务不可用（检查网络与系统听写设置）")
            return
        }
        // 扩展内请求授权：已授权直接过；未授权时系统
        // 可能不弹窗——结果非 authorized 一律走说明。
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                guard status == .authorized else {
                    self.state = .denied(
                        "语音识别未授权：打开 YANG 设置页点「语音授权」完成授权，再回来")
                    return
                }
                self.requestMicrophone()
            }
        }
    }

    private func requestMicrophone() {
        AVAudioSession.sharedInstance().requestRecordPermission {
            [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.state = .denied(
                        "麦克风未授权：打开 YANG 设置页点「语音授权」，或在系统设置里允许 YANG 使用麦克风")
                    return
                }
                self.beginRecording()
            }
        }
    }

    private func beginRecording() {
        guard let recognizer else { return }
        stopEngine()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement,
                                    options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            state = .denied("录音启动失败：\(error.localizedDescription)")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // 不强制端上识别：zh-CN 端上模型未下载时会直接
        // 失败，联网识别成功率优先（与系统听写一致）。
        self.request = request
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            state = .denied("麦克风无输入（键盘需先开启「允许完全访问」）")
            stopEngine()
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024,
                         format: format) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }
        task = recognizer.recognitionTask(with: request) {
            [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription
                        .formattedString
                    if result.isFinal { self.stop() }
                }
                if error != nil, self.isListening {
                    // 识别中断：保留已识别文字供插入，不清空。
                    self.stopEngine()
                    self.state = .idle
                }
            }
        }
        engine.prepare()
        do {
            try engine.start()
            state = .listening
        } catch {
            state = .denied("录音启动失败：\(error.localizedDescription)")
            stopEngine()
        }
    }

    func stop() {
        stopEngine()
        if isListening { state = .idle }
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }
}
