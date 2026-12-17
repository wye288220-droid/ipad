import Foundation
import Speech
import AVFoundation
import Combine

/// 原生中文语音识别状态机
public enum VoiceSpeechState: Equatable, Sendable {
    case idle
    case requestingPermission
    case listening
    case unavailable(String)

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }
}

/// 纯苹果原生中文实时语音听写（Speech + AVFoundation，无麦克风或模拟器下优雅降级不崩溃）
@MainActor
public final class VoiceSpeechRecognizer: ObservableObject {
    public nonisolated static let silenceAutoFinishSeconds: TimeInterval = 1.8
    public nonisolated static let examDomainContextualStrings: [String] = [
        "第1题", "第2题", "第3题", "第4题", "第5题",
        "第6题", "第7题", "第8题", "第9题", "第10题",
        "第11题", "第12题", "第13题", "第14题", "第15题",
        "第16题", "第17题", "第18题", "第19题", "第20题",
        "资料分析", "数量关系", "判断推理", "言语理解",
        "比重差", "两期比重", "基期", "现期", "增长率", "混合增长率",
        "增长量", "间隔增长率", "平均数增长率", "倍数", "母式", "变式",
        "截位直除", "十字交叉", "赋值法", "牛吃草"
    ]

    public nonisolated static func applyRequestOptions(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        supportsOnDevice: Bool,
        preferOnDeviceFallback: Bool
    ) {
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = examDomainContextualStrings
        if preferOnDeviceFallback && supportsOnDevice {
            request.requiresOnDeviceRecognition = true
        }
    }

    @Published public private(set) var state: VoiceSpeechState = .idle
    @Published public private(set) var liveTranscript: String = ""
    @Published public private(set) var audioLevel: Double = 0.0
    @Published public private(set) var isUsingOnDeviceFallback: Bool = false

    private let speechRecognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var hasReceivedSpokenSegment: Bool = false
    private var prefixText: String = ""
    private var transcriptHandler: ((String) -> Void)?
    private var autoFinishHandler: ((String) -> Void)?
    private var captureGeneration: Int = 0

    public init(localeIdentifier: String = "zh-CN") {
        self.speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
    }

    public func toggleListening(
        existingText: String,
        onTranscriptUpdate: @escaping (String) -> Void
    ) {
        if state.isListening || state == .requestingPermission {
            stopListening()
            return
        }
        startListening(existingText: existingText, onTranscriptUpdate: onTranscriptUpdate)
    }

    public func startListening(
        existingText: String,
        preferOnDeviceFallback: Bool = false,
        onAutoFinish: ((String) -> Void)? = nil,
        onTranscriptUpdate: @escaping (String) -> Void
    ) {
        captureGeneration &+= 1
        let gen = captureGeneration
        stopAudioPipelineOnly()
        prefixText = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
        transcriptHandler = onTranscriptUpdate
        autoFinishHandler = onAutoFinish
        hasReceivedSpokenSegment = false
        isUsingOnDeviceFallback = preferOnDeviceFallback && (speechRecognizer?.supportsOnDeviceRecognition ?? false)
        liveTranscript = prefixText

        guard let speechRecognizer else {
            state = .unavailable("系统暂不支持中文语音识别，请直接键盘输入思路路径。")
            return
        }
        let canProceedOffline = preferOnDeviceFallback && speechRecognizer.supportsOnDeviceRecognition
        guard speechRecognizer.isAvailable || canProceedOffline else {
            state = .unavailable("当前语音识别服务暂不可用（如模拟器或离线受限），请直接输入思路。")
            return
        }

        state = .requestingPermission
        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == gen else { return }
                guard authStatus == .authorized else {
                    self.state = .unavailable("未获得语音识别权限，请在系统设置开启后使用。")
                    return
                }
                AVAudioApplication.requestRecordPermission { [weak self] granted in
                    Task { @MainActor [weak self] in
                        guard let self, self.captureGeneration == gen else { return }
                        guard granted else {
                            self.state = .unavailable("未获得麦克风权限，请在系统设置开启后使用。")
                            return
                        }
                        self.beginAudioCapture(
                            recognizer: speechRecognizer,
                            generation: gen,
                            preferOnDeviceFallback: canProceedOffline
                        )
                    }
                }
            }
        }
    }

    public func stopListening() {
        captureGeneration &+= 1
        stopAudioPipelineOnly()
        if case .unavailable = state {
            return
        }
        state = .idle
    }

    private func beginAudioCapture(
        recognizer: SFSpeechRecognizer,
        generation gen: Int,
        preferOnDeviceFallback: Bool
    ) {
        guard captureGeneration == gen else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                stopAudioPipelineOnly()
                state = .unavailable("未检测到可用麦克风硬件（模拟器或静音环境），请直接键盘输入思路路径。")
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            Self.applyRequestOptions(
                request,
                supportsOnDevice: recognizer.supportsOnDeviceRecognition,
                preferOnDeviceFallback: preferOnDeviceFallback
            )
            isUsingOnDeviceFallback = request.requiresOnDeviceRecognition

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                let rms = Self.computeNormalizedRMS(buffer: buffer)
                Task { @MainActor [weak self] in
                    guard let self, self.captureGeneration == gen else { return }
                    self.audioLevel = rms
                }
            }

            engine.prepare()
            try engine.start()

            self.audioEngine = engine
            self.recognitionRequest = request
            self.state = .listening

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let spoken = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let errMsg = error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.captureGeneration == gen else { return }
                    if let spoken, !spoken.isEmpty {
                        let combined = self.prefixText.isEmpty
                            ? spoken
                            : "\(self.prefixText)\n\(spoken)"
                        self.hasReceivedSpokenSegment = true
                        self.liveTranscript = combined
                        self.transcriptHandler?(combined)
                        self.scheduleSilenceAutoFinish(generation: gen)
                    }
                    if errMsg != nil && !preferOnDeviceFallback && recognizer.supportsOnDeviceRecognition && !self.hasReceivedSpokenSegment {
                        self.stopAudioPipelineOnly()
                        self.isUsingOnDeviceFallback = true
                        self.beginAudioCapture(recognizer: recognizer, generation: gen, preferOnDeviceFallback: true)
                        return
                    }
                    if isFinal || errMsg != nil {
                        self.stopListening()
                    }
                }
            }
        } catch {
            stopAudioPipelineOnly()
            state = .unavailable("无法启动语音采集：\(error.localizedDescription)")
        }
    }

    private func scheduleSilenceAutoFinish(generation gen: Int) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: Self.silenceAutoFinishSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == gen, self.state.isListening, self.hasReceivedSpokenSegment else {
                    return
                }
                let finalText = self.liveTranscript
                self.stopListening()
                self.autoFinishHandler?(finalText)
            }
        }
    }

    private func stopAudioPipelineOnly() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        audioLevel = 0.0
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData else { return 0.0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0.0 }
        let samples = channelData[0]
        var sumSq: Float = 0
        for i in 0..<frameCount {
            let v = samples[i]
            sumSq += v * v
        }
        let rms = sqrt(sumSq / Float(frameCount))
        return min(1.0, max(0.0, Double(rms * 8.0)))
    }
}
