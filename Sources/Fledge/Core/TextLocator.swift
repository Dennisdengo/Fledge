import Foundation
import CoreGraphics

// MARK: - Layered text matching (pure)

/// A match only ever returns the tier that produced it: exact accessibility
/// text first, then case/whitespace/full-width-insensitive equality, then
/// prefix/contains, and only when accessibility yields nothing, OCR.
enum LocateTier: Int, CaseIterable {
    case accessibilityExact = 1
    case accessibilityNormalized = 2
    case accessibilityPartial = 3
    case visionOCR = 4
}

enum TextMatchKind: Int, Comparable {
    case exact = 0
    case normalizedExact = 1
    case prefix = 2
    case contains = 3

    static func < (lhs: TextMatchKind, rhs: TextMatchKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var tier: LocateTier {
        switch self {
        case .exact: return .accessibilityExact
        case .normalizedExact: return .accessibilityNormalized
        case .prefix, .contains: return .accessibilityPartial
        }
    }
}

struct WeightedMatch: Equatable {
    var kind: TextMatchKind
    var label: String
    /// Attribute weight with the exact/normalised bonus already applied.
    var score: Double
}

/// Pure string normalisation / matching helpers shared by accessibility and
/// OCR lookups. No AppKit, no screen state, no I/O.
enum TextMatcher {

    /// Case-insensitive (Unicode-aware), full-width/half-width-insensitive
    /// and whitespace-insensitive form used for layers ② and ③.
    static func normalize(_ raw: String) -> String {
        let folded = raw.folding(
            options: [.caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return folded.components(separatedBy: .whitespacesAndNewlines).joined()
    }

    /// Classify how `text` matches `query`, or nil when it does not.
    /// - `.exact`: identical after trimming outer whitespace (case-sensitive).
    /// - `.normalizedExact`: equal after ignoring case, whitespace and width.
    /// - `.prefix` / `.contains`: normalised query is a prefix / substring.
    static func matchKind(text: String, query: String) -> TextMatchKind? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !t.isEmpty else { return nil }
        if t == q { return .exact }
        let nq = normalize(q)
        let nt = normalize(t)
        guard !nq.isEmpty, !nt.isEmpty else { return nil }
        if nt == nq { return .normalizedExact }
        if nt.hasPrefix(nq) { return .prefix }
        if nt.contains(nq) { return .contains }
        return nil
    }

    /// Pick the strongest match for one UI element across its text attributes.
    /// Stronger match kinds win over higher-weighted weaker kinds within the
    /// same element; equal kinds prefer the higher attribute weight.
    static func strongestMatch(query: String, weightedTexts: [(text: String, weight: Double)]) -> WeightedMatch? {
        var best: WeightedMatch?
        for entry in weightedTexts {
            guard let kind = matchKind(text: entry.text, query: query) else { continue }
            let multiplier = (kind == .exact || kind == .normalizedExact) ? 2.0 : 1.0
            let candidate = WeightedMatch(kind: kind, label: entry.text, score: entry.weight * multiplier)
            if let current = best {
                if kind < current.kind || (kind == current.kind && candidate.score > current.score) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    /// Pick the best label from a flat list (later duplicates keep the earlier
    /// stronger candidate). Useful for deterministic pure tests and callers
    /// that already flattened their candidates.
    static func bestIndex(query: String, labels: [String]) -> (index: Int, kind: TextMatchKind)? {
        var best: (index: Int, kind: TextMatchKind)?
        for (i, label) in labels.enumerated() {
            guard let kind = matchKind(text: label, query: query) else { continue }
            if let current = best {
                if kind < current.kind { best = (i, kind) }
            } else {
                best = (i, kind)
            }
        }
        return best
    }
}

// MARK: - OCR picking (pure)

struct OCRTextItem: Equatable {
    /// Recognised text line.
    var text: String
    /// Vision normalised bounding box (origin bottom-left, 0…1).
    var boundingBox: CGRect
    var confidence: Float
}

/// Choose the best OCR text item for a query. Exact (normalised) beats
/// prefix, which beats contains; ties prefer higher confidence, then the
/// shorter recognised line (closer to the query).
enum OCRMatcher {
    static let minimumConfidence: Float = 0.1

    static func bestMatch(query: String, items: [OCRTextItem], minimumConfidence: Float = OCRMatcher.minimumConfidence) -> (index: Int, kind: TextMatchKind)? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        var best: (index: Int, kind: TextMatchKind, confidence: Float, length: Int)?
        for (i, item) in items.enumerated() {
            guard item.confidence >= minimumConfidence else { continue }
            guard let kind = TextMatcher.matchKind(text: item.text, query: q) else { continue }
            let conf = item.confidence
            let len = TextMatcher.normalize(item.text).count
            var better = best == nil
            if let b = best {
                if kind != b.kind {
                    better = kind < b.kind
                } else if conf != b.confidence {
                    better = conf > b.confidence
                } else {
                    better = len < b.length
                }
            }
            if better { best = (i, kind, conf, len) }
        }
        if let b = best { return (b.index, b.kind) }
        return nil
    }
}

// MARK: - Screen coordinates (pure)

/// Pure conversion helpers between AppKit bottom-left screen coordinates and
/// the top-left-origin global coordinate space used by CGEvent, markers and
/// OCR results. All display frames are expressed in points.
enum ScreenGeometry {
    /// Convert an AppKit screen/window frame (bottom-left origin) to the
    /// global top-left-origin coordinate space anchored at the main display.
    static func topLeftFrame(nsFrame: CGRect, mainFrame: CGRect) -> CGRect {
        CGRect(
            x: nsFrame.minX - mainFrame.minX,
            y: mainFrame.maxY - nsFrame.maxY,
            width: nsFrame.width,
            height: nsFrame.height
        )
    }

    /// The main display in top-left global coordinates: origin (0, 0).
    static func mainTopLeftFrame(mainFrame: CGRect) -> CGRect {
        CGRect(origin: .zero, size: mainFrame.size)
    }
}

/// Pure Vision bounding-box → main-display point conversion. Handles Retina
/// (image pixels ≠ display points) and multi-display origins because it maps
/// through the display's point frame in the top-left global space.
enum OCRCoordinateMapper {

    /// Convert a normalised Vision box (origin bottom-left) into a rectangle
    /// in top-left global points clamped to `displayFrame`.
    static func displayRect(visionBox: CGRect, imageSize: CGSize, displayFrame: CGRect) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0,
              displayFrame.width > 0, displayFrame.height > 0 else { return nil }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let box = visionBox.standardized.intersection(unit)
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }

        // Map to image pixels first (the actual screenshot may be downscaled
        // or Retina 2x), then to display points using the same ratio.
        let pixelX = box.minX * imageSize.width
        let pixelYFromTop = (1 - box.maxY) * imageSize.height
        let pointScaleX = displayFrame.width / imageSize.width
        let pointScaleY = displayFrame.height / imageSize.height

        return CGRect(
            x: displayFrame.minX + pixelX * pointScaleX,
            y: displayFrame.minY + pixelYFromTop * pointScaleY,
            width: box.width * imageSize.width * pointScaleX,
            height: box.height * imageSize.height * pointScaleY
        )
    }

    /// Centre point of a Vision box in top-left global screen points.
    static func displayPoint(visionBox: CGRect, imageSize: CGSize, displayFrame: CGRect) -> CGPoint? {
        guard let rect = displayRect(visionBox: visionBox, imageSize: imageSize, displayFrame: displayFrame) else { return nil }
        return CGPoint(x: rect.midX, y: rect.midY)
    }
}

// MARK: - Layered fallback policy (pure control flow)

enum LayeredResolution<A, O> {
    case first(A)
    case fallback(O)
    case none
}

enum LayeredFallback {
    /// Run the cheap synchronous accessibility lookup first; only invoke the
    /// asynchronous OCR provider when it returns nil. Kept generic and pure so
    /// tests can verify that OCR never runs on the normal (accessibility) path.
    static func resolve<A, O>(
        ax: () -> A?,
        fallback: () async -> O?
    ) async -> LayeredResolution<A, O> {
        if let hit = ax() { return .first(hit) }
        if let hit = await fallback() { return .fallback(hit) }
        return .none
    }
}

// MARK: - Failure explanation

enum LocateFailureKind: Equatable {
    case emptyTarget
    case screenRecordingDenied
    case captureFailed
    case noRecognizableText
    case ocrMiss
    case targetNotForeground
    case accessibilitySkipped // accessibility lookup could not run (permission / target app)
}

enum AXStageStatus: Equatable {
    case notTrusted
    case noTargetApp
    case noMatch
}

struct LocateFailure: Equatable {
    var kind: LocateFailureKind
    var query: String
    var ocrCount: Int = 0
    var axStatus: AXStageStatus = .noMatch

    var message: String {
        LocateFailureText.describe(kind: kind, query: query, ocrCount: ocrCount, axStatus: axStatus)
    }

    static func make(_ kind: LocateFailureKind, query: String, ocrCount: Int = 0, axStatus: AXStageStatus = .noMatch) -> LocateFailure {
        LocateFailure(kind: kind, query: query, ocrCount: ocrCount, axStatus: axStatus)
    }
}

/// Bilingual, explicit reasons for a failed locate. Every string goes through
/// `L(zh, en)`; no blind clicks are attempted when a locate fails.
enum LocateFailureText {

    static func axSummary(_ status: AXStageStatus) -> String {
        switch status {
        case .notTrusted:
            return L("辅助功能未授权，未能读取界面文本",
                     "Accessibility is not authorised, so interface text lookup was skipped")
        case .noTargetApp:
            return L("没有可读取的目标应用",
                     "no target app was available to inspect")
        case .noMatch:
            return L("辅助功能文本匹配未找到（已尝试精确、忽略大小写/空白/全半角、包含/前缀）",
                     "accessibility text lookup found no match (tried exact, case/whitespace/full-width-insensitive, prefix/contains)")
        }
    }

    static func describe(kind: LocateFailureKind, query: String, ocrCount: Int, axStatus: AXStageStatus) -> String {
        let q = Fmt.truncate(query, 24)
        let ax = axSummary(axStatus)
        switch kind {
        case .emptyTarget:
            return L("定位目标为空，无法查找元素（不会点击）。",
                     "The locate target is empty — nothing was searched and nothing was clicked.")
        case .screenRecordingDenied:
            return L("没有找到「\(q)」：\(ax)；屏幕录制未授权，无法用 OCR 文字识别回退。请到「系统设置 › 隐私与安全性 › 屏幕录制」中打开「初羽」（也可能显示为 Fledge）的开关，列表里没有时点「+」添加应用的 Fledge.app，或确认目标文字清晰可见。",
                     "Couldn’t locate “\(q)”: \(ax); Screen Recording is not authorised, so the OCR fallback is unavailable. Turn on Fledge under System Settings › Privacy & Security › Screen Recording (if it isn't listed, click “+” and add Fledge.app from Applications), or make sure the text is visible.")
        case .captureFailed:
            return L("没有找到「\(q)」：\(ax)；主屏截图失败，无法用 OCR 回退（请检查屏幕录制权限或显示器状态）。",
                     "Couldn’t locate “\(q)”: \(ax); capturing the main display failed, so the OCR fallback could not run (check Screen Recording permission or display state).")
        case .noRecognizableText:
            return L("没有找到「\(q)」：\(ax)；OCR 在主屏截图中未识别到任何文字（请确认目标文字显示在主屏且清晰可见）。",
                     "Couldn’t locate “\(q)”: \(ax); OCR recognised no text on the main display screenshot (make sure the target text is visible and sharp).")
        case .ocrMiss:
            return L("没有找到「\(q)」：\(ax)；OCR 已识别 \(ocrCount) 段文字但仍无匹配。请确认文字拼写/可见性，或改用坐标命令。",
                     "Couldn’t locate “\(q)”: \(ax); OCR recognised \(ocrCount) text segments but none matched. Check the spelling/visibility, or use coordinate commands.")
        case .targetNotForeground:
            return L("没有找到「\(q)」：\(ax)；目标应用不在前台，无法用 OCR 识别其界面文字。请先把目标应用切到前台后重试。",
                     "Couldn’t locate “\(q)”: \(ax); the target app is not in the foreground, so its UI text cannot be read by OCR. Bring the target app to the front and retry.")
        case .accessibilitySkipped:
            return L("没有找到「\(q)」：\(ax)。请确认目标文字可见，或到「系统设置 › 隐私与安全性 › 系统与 App 保护覆盖」（旧版系统叫“辅助功能 / 无障碍”）/ 屏幕录制里检查权限。",
                     "Couldn’t locate “\(q)”: \(ax). Make sure the text is visible, or check Accessibility (System & App Protection Override on macOS 27) / Screen Recording permissions.")
        }
    }
}
