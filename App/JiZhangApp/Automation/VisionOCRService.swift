import CoreGraphics
import Foundation
import ImageIO
import Vision

enum VisionOCRError: LocalizedError, Sendable {
    case invalidImageData

    var errorDescription: String? {
        switch self {
        case .invalidImageData:
            "无法解析图片数据，请选择有效的截图文件。"
        }
    }
}

public struct VisionOCRService: Sendable {
    private struct RecognizedFragment {
        let text: String
        let midY: CGFloat
        let minY: CGFloat
        let maxY: CGFloat
        let minX: CGFloat
        let height: CGFloat
    }

    public static func recognizeTextLines(from imageData: Data) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            guard !imageData.isEmpty,
                  let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw VisionOCRError.invalidImageData
            }

            let orientation = extractOrientation(from: source)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(
                cgImage: cgImage,
                orientation: orientation,
                options: [:]
            )
            try handler.perform([request])

            let fragments: [RecognizedFragment] = (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else {
                    return nil
                }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return nil
                }
                let box = observation.boundingBox
                return RecognizedFragment(
                    text: trimmed,
                    midY: box.midY,
                    minY: box.minY,
                    maxY: box.maxY,
                    minX: box.minX,
                    height: box.height
                )
            }

            return groupIntoReadingOrderLines(fragments)
        }.value
    }

    private static func extractOrientation(from source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = properties[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: raw) else {
            return .up
        }
        return orientation
    }

    /// Groups observations sharing a visual horizontal row so key-value pairs (e.g. "账户余额 ¥9999.00"
    /// or "实付金额 ¥38.50") stay on one line for downstream receipt heuristics.
    private static func groupIntoReadingOrderLines(_ fragments: [RecognizedFragment]) -> [String] {
        guard !fragments.isEmpty else { return [] }

        // Vision boundingBox origin is bottom-left, so higher midY appears earlier on screen.
        let sorted = fragments.sorted { lhs, rhs in
            if lhs.midY != rhs.midY {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        var rows: [[RecognizedFragment]] = []
        for fragment in sorted {
            if let anchor = rows.last?.first {
                let minHeight = min(fragment.height, anchor.height)
                let overlap = min(fragment.maxY, anchor.maxY) - max(fragment.minY, anchor.minY)
                let sameRow = minHeight > 0 && (
                    overlap / minHeight >= 0.4
                        || abs(fragment.midY - anchor.midY) <= minHeight * 0.5
                )
                if sameRow {
                    rows[rows.count - 1].append(fragment)
                    continue
                }
            }
            rows.append([fragment])
        }

        return rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }
}
