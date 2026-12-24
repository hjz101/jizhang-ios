import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional Tier 2 on-device parser backed by Apple `FoundationModels` when available.
public struct FoundationModelsParser: Sendable {
    public init() {}

    public static var isHardwareAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    public func parse(_ text: String, referenceDate: Date = Date()) async -> [ParsedEntryDraft]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else {
                return nil
            }
            do {
                let session = LanguageModelSession(
                    model: SystemLanguageModel.default,
                    instructions: SmartEntryPrompt.systemInstructions
                )
                let response = try await session.respond(to: trimmed)
                return SmartEntryJSONDecoder.decode(
                    response.content,
                    referenceDate: referenceDate,
                    tier: .tier2OnDevice,
                    defaultConfidence: 80
                )
            } catch {
                return nil
            }
        }
        #endif

        return nil
    }
}
