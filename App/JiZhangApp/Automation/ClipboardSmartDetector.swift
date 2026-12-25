import Foundation
import LedgerCore
import UIKit

struct DetectedClipboardEntry: Identifiable, Equatable {
    let id = UUID()
    let sourceLabel: String
    let rawText: String
    let kind: TransactionKind
    let amountMinor: Int64
    let merchant: String
    let occurredAtMs: Int64
    let accountHint: String?
    let cardLast4: String?
}

@MainActor
final class ClipboardSmartDetector {
    static let shared = ClipboardSmartDetector()

    private var lastInspectedChangeCount: Int = -1
    private var dismissedFingerprints: Set<String> = []

    private init() {}

    /// Inspects `UIPasteboard.general` only when `changeCount` advances and contains numeric patterns,
    /// avoiding repeated iOS paste banners for unrelated text or already-handled copies.
    func detectCandidateIfChanged() async -> DetectedClipboardEntry? {
        let pasteboard = UIPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastInspectedChangeCount, pasteboard.hasStrings else {
            return nil
        }

        // Pre-screen with keyPath detectPatterns(for: [\.number]) off-MainActor so UIKit's
        // background completion queue never trips Swift 6 MainActor executor assertions.
        let hasNumber = await Self.detectNumberPattern(in: pasteboard)
        lastInspectedChangeCount = currentCount
        guard hasNumber else { return nil }

        guard let text = pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text.count <= 400 else {
            return nil
        }

        let fingerprint = "\(currentCount)|\(text.prefix(80))"
        guard !dismissedFingerprints.contains(fingerprint) else { return nil }

        // 1. Prefer structured bank/payment SMS parsing.
        if let sms = BankSMSParser.parse(text) {
            return DetectedClipboardEntry(
                sourceLabel: "剪贴板银行短信",
                rawText: text,
                kind: sms.kind,
                amountMinor: sms.amountMinor,
                merchant: sms.merchant ?? (sms.accountHint ?? "银行动账"),
                occurredAtMs: sms.occurredAtMs,
                accountHint: sms.accountHint,
                cardLast4: sms.cardLast4
            )
        }

        // 2. Fallback to natural-language rule parser only when text looks like a short spending note with currency cues.
        let hasSpendCue = text.contains("元") || text.contains("¥") || text.contains("￥")
            || text.contains("块") || text.contains("消费") || text.contains("支出") || text.contains("付款")
        guard hasSpendCue else { return nil }

        let drafts = RuleBasedNaturalLanguageParser.parse(text)
        guard drafts.count == 1, let first = drafts.first, first.amountMinor > 0 else {
            return nil
        }

        return DetectedClipboardEntry(
            sourceLabel: "剪贴板快捷记账",
            rawText: text,
            kind: first.kind,
            amountMinor: first.amountMinor,
            merchant: first.merchant,
            occurredAtMs: first.occurredAtMs,
            accountHint: nil,
            cardLast4: nil
        )
    }

    func markDismissed(_ entry: DetectedClipboardEntry) {
        dismissedFingerprints.insert("\(lastInspectedChangeCount)|\(entry.rawText.prefix(80))")
    }

    private nonisolated static func detectNumberPattern(in pasteboard: UIPasteboard) async -> Bool {
        let patterns: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.number]
        return await withCheckedContinuation { continuation in
            pasteboard.detectPatterns(for: patterns) { result in
                switch result {
                case .success(let matched):
                    continuation.resume(returning: matched.contains(\.number))
                case .failure:
                    continuation.resume(returning: false)
                }
            }
        }
    }
}
