import Foundation
import AVFoundation
import Speech

/// 键盘内语音识别（系统 SFSpeechRecognizer 兜底）。
///
/// 离线模型（SenseVoice/Zipformer）推理引擎
/// （sherpa-onnx 运行时）尚未接入，模型下载了也不会
/// 走离线——面板如实标注，识别一律走系统语音，
/// 绝不假装离线。引擎接入点 VoiceModels.OfflineVoiceEngine。
///
/// 6.2 修复（此前点语音录不上/不出字/不上屏）：
/// 1. 键盘扩展 Info.plist 缺麦克风/语音识别用途说明
///    （只有主 App 有）→ 扩展里请求授权直接被拒或
///    不弹窗。已在 project.yml 扩展 target 补齐。
/// 2. 停止时 task.cancel() 把最终结果一起丢掉 →
///    改 endAudio + finish()，等最终结果（最多 1.5s）
///    再回调上屏；长按空格松手/点停止都自动上屏，
///    不再要用户多点一次「插入这段话」。
/// 3. 不查完全访问就开录 → 无完全访问时麦克风根本
///    不可用却假装在听。先查，缺了明确报错。
/// 4. 音频会话 .measurement 模式压输入处理 → 改
///    .record/.default + duckOthers；tap 缓冲 1024
///    太小易丢帧 → 4096；格式无声道时明确报错。
/// 5. 授权状态先查后请：已拒绝直接给去设置的话，
///    不再反复请求一个注定被拒的弹窗。
/// 6. 识别出错保留已识别文字并回调，不清空不静默。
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
    private var stopCompletion: ((String) -> Void)?
    private var stopTimer: Timer?

    var isListening: Bool { state == .listening }

    func start(fullAccess: Bool) {
        guard !isListening else { return }
        transcript = ""
        guard fullAccess else {
            state = .denied(
                "语音需要「允许完全访问」：系统设置 → 通用 → 键盘 → 键盘 → YANG键盘 → 打开完全访问")
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            state = .denied(
                "语音识别服务不可用（检查网络，或切系统键盘用听写）")
            return
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            requestMicrophone()
        case .denied, .restricted:
            state = .denied(
                "语音识别已被拒绝：系统设置 → YANG → 打开「语音识别」，或在 YANG 设置 → YANG 键盘点「语音授权」")
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization {
                [weak self] status in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if status == .authorized {
                        self.requestMicrophone()
                    } else {
                        self.state = .denied(
                            "语音识别未授权：打开 YANG 设置 → YANG 键盘点「语音授权」完成授权，再回来")
                    }
                }
            }
        @unknown default:
            state = .denied("语音识别授权状态未知，请到 YANG 里重新授权")
        }
    }

    private func requestMicrophone() {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            beginRecording()
        case .denied:
            state = .denied(
                "麦克风已被拒绝：系统设置 → YANG → 打开「麦克风」，或在 YANG 设置 → YANG 键盘点「语音授权」")
        case .undetermined:
            if #available(iOS 17.0, *) {
                AVAudioApplication.shared
                    .requestRecordPermission { [weak self] granted in
                        DispatchQueue.main.async {
                            guard let self else { return }
                            if granted {
                                self.beginRecording()
                            } else {
                                self.state = .denied(
                                    "麦克风未授权：打开 YANG 设置 → YANG 键盘点「语音授权」")
                            }
                        }
                    }
            } else {
                session.requestRecordPermission {
                    [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if granted {
                            self.beginRecording()
                        } else {
                            self.state = .denied(
                                "麦克风未授权：打开 YANG 设置 → YANG 键盘点「语音授权」")
                        }
                    }
                }
            }
        @unknown default:
            state = .denied("麦克风授权状态未知，请到 YANG 里重新授权")
        }
    }

    private func beginRecording() {
        guard let recognizer else { return }
        teardown(cancelTask: true)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default,
                                    options: .duckOthers)
            try session.setActive(
                true, options: .notifyOthersOnDeactivation)
        } catch {
            state = .denied(
                "录音启动失败：\(error.localizedDescription)")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        // 不强制端上识别：zh-CN 端上模型未下载时会直接
        // 失败，联网识别成功率优先（与系统听写一致）。
        self.request = request
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0
        else {
            state = .denied(
                "麦克风无输入（确认已开「允许完全访问」且 YANG 已获麦克风授权）")
            teardown(cancelTask: true)
            return
        }
        input.installTap(onBus: 0, bufferSize: 4096,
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
                    if result.isFinal {
                        self.finishStop()
                    }
                }
                if error != nil {
                    // 出错也把已识别的文字交回去上屏，
                    // 不清空、不静默失败。
                    if self.stopCompletion != nil {
                        self.finishStop()
                    } else if self.isListening {
                        self.teardown(cancelTask: false)
                        self.state = self.transcript.isEmpty
                            ? .denied("识别中断，没听清，再试一次")
                            : .idle
                    }
                }
            }
        }
        engine.prepare()
        do {
            try engine.start()
            state = .listening
        } catch {
            state = .denied(
                "录音启动失败：\(error.localizedDescription)")
            teardown(cancelTask: true)
        }
    }

    /// 停止并等最终结果，然后回调文字供上屏。
    /// 没在录音时直接回调已有文字（可能是空）。
    func stop(completion: @escaping (String) -> Void) {
        guard isListening else {
            completion(transcript)
            return
        }
        stopCompletion = completion
        state = .idle
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        task?.finish()
        // 最终结果迟迟不来就用当前文字上屏，不卡死。
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(
            withTimeInterval: 1.5, repeats: false) {
            [weak self] _ in
            self?.finishStop()
        }
    }

    /// 直接取消（切面板/键盘消失），不上屏。
    func cancel() {
        stopTimer?.invalidate()
        stopTimer = nil
        stopCompletion = nil
        teardown(cancelTask: true)
        if isListening { state = .idle }
    }

    private func finishStop() {
        stopTimer?.invalidate()
        stopTimer = nil
        let completion = stopCompletion
        stopCompletion = nil
        let text = transcript
        teardown(cancelTask: false)
        if isListening { state = .idle }
        completion?(text)
    }

    private func teardown(cancelTask: Bool) {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        request = nil
        if cancelTask { task?.cancel() }
        task = nil
        try? AVAudioSession.sharedInstance()
            .setActive(false,
                       options: .notifyOthersOnDeactivation)
    }
}
