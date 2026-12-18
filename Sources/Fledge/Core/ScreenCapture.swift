import AppKit
import ScreenCaptureKit
import CoreGraphics

/// Screen observations for the planner model.
enum ScreenCaptureService {

    static func hasPermission() -> Bool { CGPreflightScreenCaptureAccess() }

    /// OCR fallback snapshot: main display image plus its frame in points in
    /// the global top-left-origin coordinate space used by CGEvent/markers.
    struct OCRScreenSnapshot {
        var image: CGImage
        var displayFrame: CGRect
    }

    /// Primary display (the one owning the menu bar / CGMainDisplayID).
    static func primaryScreen() -> NSScreen? {
        let mainID = CGMainDisplayID()
        return NSScreen.screens.first { screen in
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(num.uint32Value) == mainID
            }
            return false
        } ?? NSScreen.screens.first
    }

    /// Main display frame in top-left global points (origin 0,0 for the main
    /// display; secondary displays are handled by `ScreenGeometry`).
    static func mainDisplayFrameTopLeft() -> CGRect? {
        guard let screen = primaryScreen() else { return nil }
        return ScreenGeometry.topLeftFrame(nsFrame: screen.frame, mainFrame: screen.frame)
    }

    /// Capture the main display as a CGImage for the lightweight OCR fallback.
    /// Only called when accessibility matching failed, so normal locate paths
    /// never pay for a screenshot or Vision request.
    static func captureMainDisplayForOCR(maxWidth: CGFloat = 1600) async -> OCRScreenSnapshot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else { return nil }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let ownApps = content.applications.filter { $0.processID == myPID }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            let w = CGFloat(display.width)
            let h = CGFloat(display.height)
            let scale = min(1, maxWidth / max(w, 1))
            cfg.width = max(2, Int((w * scale).rounded()))
            cfg.height = max(2, Int((h * scale).rounded()))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            cfg.ignoreGlobalClipSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            guard let frame = mainDisplayFrameTopLeft() else { return nil }
            return OCRScreenSnapshot(image: image, displayFrame: frame)
        } catch {
            return nil
        }
    }

    /// Scale dimensions so the longest edge is at most `maxEdge` (never upscale).
    static func scaledDimensions(width: CGFloat, height: CGFloat, maxEdge: CGFloat) -> (width: Int, height: Int) {
        let w = max(1, width)
        let h = max(1, height)
        let cap = max(2, maxEdge)
        let scale = min(1, cap / max(w, h))
        return (max(2, Int((w * scale).rounded())), max(2, Int((h * scale).rounded())))
    }

    static func jpegData(from image: CGImage, quality: CGFloat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        let q = min(1, max(0.1, quality))
        return rep.representation(using: .jpeg, properties: [.compressionFactor: q])
    }

    /// A downscaled JPEG of the current main display, or nil when permission is missing.
    /// The app's own windows are excluded so the model never describes our own UI.
    /// `maxEdge` caps the longest edge in pixels and `quality` (0.1–1.0) sets JPEG compression.
    static func captureMainDisplayJPEG(maxEdge: CGFloat = 1280, quality: CGFloat = 0.62) async -> Data? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { return nil }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let ownApps = content.applications.filter { $0.processID == myPID }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            let w = CGFloat(display.width)
            let h = CGFloat(display.height)
            let dims = scaledDimensions(width: w, height: h, maxEdge: maxEdge)
            cfg.width = dims.width
            cfg.height = dims.height
            cfg.showsCursor = true
            cfg.ignoreShadowsSingleWindow = true
            cfg.ignoreGlobalClipSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return jpegData(from: image, quality: quality)
        } catch {
            return nil
        }
    }

    /// Plain-text description of the foreground window, always safe to include.
    /// `maxEdge` must match the configured screenshot cap so the coordinate
    /// conversion formula quoted to the model reflects the real image size.
    static func screenSummary(maxEdge: CGFloat = 1280) -> String {
        var parts: [String] = []
        if let screen = NSScreen.main {
            let size = screen.frame.size
            let scale = screen.backingScaleFactor
            let w = Int(size.width.rounded())
            let h = Int(size.height.rounded())
            let pixelW = Int(CGDisplayPixelsWide(CGMainDisplayID()))
            let pixelH = Int(CGDisplayPixelsHigh(CGMainDisplayID()))
            let shot: (width: Int, height: Int)
            if pixelW > 0 && pixelH > 0 {
                shot = scaledDimensions(width: CGFloat(pixelW), height: CGFloat(pixelH), maxEdge: maxEdge)
            } else {
                shot = scaledDimensions(width: CGFloat(w), height: CGFloat(h), maxEdge: maxEdge)
            }
            parts.append("主屏幕：\(w) × \(h) 点（左上角为原点，x 向右、y 向下；Retina 缩放 \(String(format: "%.0f", scale))x）。截图像素尺寸 \(shot.width) × \(shot.height)，换算到点坐标：点 = 截图坐标 × \(w)/\(shot.width)（横向）、× \(h)/\(shot.height)（纵向）。")
        }
        if let app = NSWorkspace.shared.frontmostApplication {
            parts.append("前台应用：\(app.localizedName ?? "未知")（\(app.bundleIdentifier ?? "-")）")
        }
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            var titles: [String] = []
            for info in list.prefix(24) {
                let layer = info[kCGWindowLayer as String] as? Int ?? 0
                guard layer == 0 else { continue }
                let owner = info[kCGWindowOwnerName as String] as? String ?? ""
                let name = info[kCGWindowName as String] as? String ?? ""
                if owner.isEmpty { continue }
                let line = name.isEmpty ? owner : "\(owner) — \(name)"
                if !titles.contains(line) { titles.append(line) }
                if titles.count >= 8 { break }
            }
            if !titles.isEmpty {
                parts.append("屏幕上的窗口：" + titles.joined(separator: "；"))
            }
        }
        return parts.joined(separator: "\n")
    }
}
