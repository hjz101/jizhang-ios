import AVFoundation
import LedgerCore
import SwiftUI

/// Swift 6 safe AVSpeechSynthesizer wrapper (all delegate hooks live in a nonisolated bridge).
@Observable
@MainActor
final class SpeechBriefingPlayer {
    var isSpeaking = false
    private let bridge = SpeechSynthBridge()

    func speak(_ text: String) {
        stop()
        isSpeaking = true
        bridge.speak(text) { [weak self] in
            Task { @MainActor [weak self] in
                self?.isSpeaking = false
            }
        }
    }

    func stop() {
        bridge.stop()
        isSpeaking = false
    }
}

private final class SpeechSynthBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var onFinish: (@Sendable () -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, onFinish: @escaping @Sendable () -> Void) {
        lock.withLock { self.onFinish = onFinish }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    func stop() {
        lock.withLock { onFinish = nil }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in
            let current = onFinish
            onFinish = nil
            return current
        }
        cb?()
    }
}

struct VoiceConciergeSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var dictation = VoiceDictationController()
    @State private var speaker = SpeechBriefingPlayer()
    @State private var inputText = ""
    @State private var turns: [ConciergeTurnResponse] = []
    @State private var lastCreatedTxID: UUID?
    @State private var autoSpeakReplies = true
    @State private var dailyBriefingText = ""
    @State private var errorMessage: String?

    private let quickSamples: [String] = [
        "中午吃面28，下午打车35，看看本月花了多少",
        "把 1999 的降噪耳机放进冷静期",
        "刚才那笔改成 42 块",
        "帮我播报今天的安全预算总结"
    ]

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                VStack(spacing: 12) {
                    // Daily 30s Audio Briefing Card
                    briefingCard(accent: accent)

                    // Multi-turn Chat Log
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if turns.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "waveform.circle.fill")
                                        .font(.system(size: 40))
                                        .foregroundStyle(accent)
                                    Text("全语音多轮 AI 财务管家")
                                        .font(.headline.weight(.semibold))
                                    Text("一句话可以同时记多笔账、查预算、丢进冷静期，还能继续说「刚才那笔改成 42 块」上下文纠错。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .cardContainerStyle(padding: 20, cornerRadius: 22)
                            } else {
                                ForEach(turns) { turn in
                                    turnBubbles(turn, accent: accent)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if let msg = errorMessage ?? dictation.errorMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                    }

                    // Quick command chips
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickSamples, id: \.self) { sample in
                                Button {
                                    sendUtterance(sample)
                                } label: {
                                    Text(sample)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(accent.opacity(0.14)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    // Bottom input + mic bar
                    HStack(spacing: 10) {
                        Button {
                            toggleVoiceRecording()
                        } label: {
                            Image(systemName: dictation.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(dictation.isRecording ? .red : accent)
                        }
                        .buttonStyle(.plain)

                        TextField(dictation.isRecording ? "正在聆听中…" : "说或输入指令…", text: $inputText)
                            .font(.subheadline)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.08)))
                            .submitLabel(.send)
                            .onSubmit { sendUtterance(inputText) }

                        Button {
                            sendUtterance(inputText)
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            .navigationTitle("AI 语音财务管家")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dictation.stopListening()
                        speaker.stop()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Toggle(isOn: $autoSpeakReplies) {
                        Image(systemName: autoSpeakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    }
                    .toggleStyle(.button)
                }
            }
            .onChange(of: dictation.transcript) { _, newText in
                if !newText.isEmpty {
                    inputText = newText
                }
            }
            .onDisappear {
                dictation.stopListening()
                speaker.stop()
            }
            .task {
                loadDailyBriefing()
            }
        }
    }

    private func briefingCard(accent: Color) -> some View {
        HStack(spacing: 12) {
            Button {
                if speaker.isSpeaking {
                    speaker.stop()
                } else if !dailyBriefingText.isEmpty {
                    speaker.speak(dailyBriefingText)
                }
            } label: {
                Image(systemName: speaker.isSpeaking ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text("每日 30 秒财务语音播报（\(environment.companionPersona.displayName)）")
                    .font(.caption.weight(.semibold))
                Text(dailyBriefingText.isEmpty ? "正在生成今日播报…" : dailyBriefingText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .cardContainerStyle(padding: 12, cornerRadius: 18)
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func turnBubbles(_ turn: ConciergeTurnResponse, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 40)
                Text(turn.userUtterance)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(accent))
            }

            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(turn.assistantReply)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    if !turn.createdTransactionIDs.isEmpty || !turn.createdWishlistIDs.isEmpty {
                        HStack(spacing: 8) {
                            if !turn.createdTransactionIDs.isEmpty {
                                Label("已入账 \(turn.createdTransactionIDs.count) 笔", systemImage: "checkmark.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                            if !turn.createdWishlistIDs.isEmpty {
                                Label("冷静期 +\(turn.createdWishlistIDs.count)", systemImage: "snowflake")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }
                .padding(12)
                .cardContainerStyle(padding: 0, cornerRadius: 16)
                Spacer(minLength: 30)
            }
        }
    }

    private func loadDailyBriefing() {
        dailyBriefingText = (try? environment.voiceConciergeEngine.generateDailyBriefing(
            ledgerID: environment.activeLedgerID,
            persona: environment.companionPersona
        )) ?? "今日账本已就绪，点麦克风随时开口记账。"
    }

    private func toggleVoiceRecording() {
        if dictation.isRecording {
            dictation.stopListening()
            let captured = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !captured.isEmpty {
                sendUtterance(captured)
            }
        } else {
            speaker.stop()
            inputText = ""
            dictation.startListening { text in
                inputText = text
            }
        }
    }

    private func sendUtterance(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        dictation.stopListening()
        inputText = ""
        errorMessage = nil

        do {
            let response = try environment.voiceConciergeEngine.executeTurn(
                utterance: trimmed,
                ledgerID: environment.activeLedgerID,
                actorID: environment.localUserID,
                defaultAccountID: environment.lastUsedAccountID,
                lastCreatedTransactionID: lastCreatedTxID,
                persona: environment.companionPersona
            )
            turns.append(response)
            if let latestID = response.createdTransactionIDs.last {
                lastCreatedTxID = latestID
            }
            if !response.createdTransactionIDs.isEmpty || !response.createdWishlistIDs.isEmpty {
                environment.notifyMutation()
                loadDailyBriefing()
            }
            if autoSpeakReplies {
                speaker.speak(response.assistantReply)
            }
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
