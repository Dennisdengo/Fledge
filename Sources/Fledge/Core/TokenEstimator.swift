import Foundation
import ImageIO

/// Dependency-free heuristic token estimator for chat requests.
///
/// Method (documented in the README):
/// - CJK ideographs / kana / Hangul / CJK & full-width punctuation: ≈ 1 token
///   per character.
/// - All other characters (Latin letters, digits, ASCII punctuation, spaces):
///   ≈ 4 characters per token, rounded up.
/// - Per message overhead: 4 tokens; plus 3 tokens for reply priming.
/// - Image parts: 85 + 170 × ceil(width / 512) × ceil(height / 512) tokens
///   (512 px tiles, OpenAI-style high-detail approximation). Dimensions are
///   read from the JPEG header via ImageIO; unreadable data falls back to 765.
enum TokenEstimator {
    static let messageOverhead = 4
    static let replyPriming = 3
    static let imageBaseTokens = 85
    static let imageTileTokens = 170
    static let imageTileSize = 512
    static let imageFallbackTokens = 765

    static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F,   // CJK symbols & punctuation
             0x3040...0x30FF,   // Hiragana + Katakana
             0x3400...0x4DBF,   // CJK Ext A
             0x4E00...0x9FFF,   // CJK Unified
             0xAC00...0xD7AF,   // Hangul syllables
             0xF900...0xFAFF,   // CJK compatibility
             0xFF00...0xFFEF:   // Full-width forms
            return true
        default:
            return false
        }
    }

    /// Estimated tokens for a text string.
    static func estimate(text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if isCJK(scalar) { cjk += 1 } else { other += 1 }
        }
        return cjk + Int((Double(other) / 4.0).rounded(.up))
    }

    /// Estimated image tokens from pixel dimensions (512 px tiles).
    static func estimateImage(width: Int, height: Int) -> Int {
        let w = max(1, width)
        let h = max(1, height)
        let cols = Int((Double(w) / Double(imageTileSize)).rounded(.up))
        let rows = Int((Double(h) / Double(imageTileSize)).rounded(.up))
        return imageBaseTokens + imageTileTokens * max(1, cols) * max(1, rows)
    }

    static func imageSize(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = props[kCGImagePropertyPixelHeight] as? NSNumber,
              w.intValue > 0, h.intValue > 0 else { return nil }
        return (w.intValue, h.intValue)
    }

    static func estimateImage(data: Data) -> Int {
        guard let size = imageSize(from: data) else { return imageFallbackTokens }
        return estimateImage(width: size.width, height: size.height)
    }

    /// Decode a `data:image/...;base64,...` URL into raw image bytes.
    static func decodeDataURL(_ url: String) -> Data? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        let payload = String(url[url.index(after: comma)...])
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }

    /// Estimated total request tokens for a chat message list. Base64 image
    /// strings are never counted as text; only their pixel dimensions matter.
    static func estimate(messages: [ChatTurn]) -> Int {
        var total = replyPriming
        for turn in messages {
            total += messageOverhead + estimate(text: turn.text)
            if turn.role == "user", let url = turn.imageDataURL, !url.isEmpty {
                if let data = decodeDataURL(url) {
                    total += estimateImage(data: data)
                } else {
                    total += imageFallbackTokens
                }
            }
        }
        return total
    }

    /// Group digits with commas, e.g. 1240 → "1,240".
    static func formatted(_ tokens: Int) -> String {
        let digits = Array(String(max(0, tokens)))
        var out: [Character] = []
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return String(out)
    }
}
