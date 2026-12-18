import Foundation
import CoreGraphics
import Vision

/// Vision.framework OCR wrapper (Chinese + English). Only invoked by the
/// layered locator when accessibility text lookup produced no match.
enum VisionOCR {

    /// Recognise text lines in a screenshot. Returns nil when Vision fails so
    /// the caller can report an explicit OCR failure; returns an empty array
    /// when the request succeeded but no text was found.
    static func recognizeText(in image: CGImage, languages: [String] = ["zh-Hans", "en-US"]) async -> [OCRTextItem]? {
        await withCheckedContinuation { (cont: CheckedContinuation<[OCRTextItem]?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = languages
                request.usesLanguageCorrection = true
                request.minimumTextHeight = 0.004
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    cont.resume(returning: nil)
                    return
                }
                var items: [OCRTextItem] = []
                if let results = request.results {
                    for observation in results {
                        guard let candidate = observation.topCandidates(1).first else { continue }
                        let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        items.append(OCRTextItem(
                            text: text,
                            boundingBox: observation.boundingBox,
                            confidence: candidate.confidence
                        ))
                    }
                }
                cont.resume(returning: items)
            }
        }
    }
}
