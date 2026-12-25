import AVFoundation
import Foundation
import Observation
import Speech

@Observable
@MainActor
final class VoiceDictationController {
    private(set) var isRecording: Bool = false
    private(set) var transcript: String = ""
    private(set) var statusMessage: String?
    private(set) var errorMessage: String?
    private(set) var normalizedLevel: Double = 0

    private let recognizer: SFSpeechRecognizer? = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    var isOnDeviceSupported: Bool {
        recognizer?.supportsOnDeviceRecognition ?? false
    }

    func startListening(onTranscriptUpdate: @escaping @MainActor (String) -> Void) {
        guard !isRecording else { return }
        errorMessage = nil
        statusMessage = "正在请求语音权限…"

        Task {
            let authorized = await requestPermissions()
            guard authorized else {
                statusMessage = nil
                return
            }
            beginAudioSessionAndRecognition(onTranscriptUpdate: onTranscriptUpdate)
        }
    }

    func stopListening() {
        guard isRecording || recognitionTask != nil else { return }
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.finish()
        recognitionTask = nil
        recognitionRequest = nil
        isRecording = false
        normalizedLevel = 0
        statusMessage = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func requestPermissions() async -> Bool {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            errorMessage = "未获得语音识别权限，请在系统设置中开启「语音识别」。"
            return false
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = "未获得麦克风权限，请在系统设置中开启「麦克风」。"
            return false
        }
        return true
    }

    private func beginAudioSessionAndRecognition(onTranscriptUpdate: @escaping @MainActor (String) -> Void) {
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "当前设备中文语音识别暂不可用。"
            statusMessage = nil
            return
        }

        stopListening()
        transcript = ""

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
                statusMessage = "本机离线聆听中…"
            } else {
                statusMessage = "聆听中…"
            }
            self.recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                request.append(buffer)
                let power = Self.rmsLevel(from: buffer)
                Task { @MainActor [weak self] in
                    self?.normalizedLevel = power
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString
                        self.transcript = text
                        onTranscriptUpdate(text)
                        if result.isFinal {
                            self.stopListening()
                        }
                    }
                    if let error, self.isRecording {
                        let nsError = error as NSError
                        // Ignore benign cancellation codes when user manually stops.
                        if nsError.code != 216 && nsError.code != 1110 {
                            self.errorMessage = "语音识别中断：\(error.localizedDescription)"
                        }
                        self.stopListening()
                    }
                }
            }
        } catch {
            errorMessage = "无法启动麦克风录音：\(error.localizedDescription)"
            stopListening()
        }
    }

    private nonisolated static func rmsLevel(from buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        return min(1.0, max(0.0, Double(rms) * 8.0))
    }
}
