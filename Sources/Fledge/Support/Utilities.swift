import SwiftUI
import AppKit
import Foundation

// MARK: - Color helpers

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Palette (light blue)

enum Palette {
    static let skyTop = Color(hex: 0xECF5FF)
    static let skyMid = Color(hex: 0xD5E7FF)
    static let skyBottom = Color(hex: 0xF4F9FF)

    static let ink = Color(hex: 0x0F2440)
    /// Secondary copy — kept dark enough to stay readable on glass surfaces.
    static let ink2 = Color(hex: 0x3C5471)
    /// De-emphasised labels (captions, headers): grey-blue, still AA on white.
    static let ink3 = Color(hex: 0x5E7694)

    static let blue = Color(hex: 0x1F7BFF)
    static let blueDeep = Color(hex: 0x0F5AD6)
    static let blueSoft = Color(hex: 0x8FC2FF)
    static let cyan = Color(hex: 0x5CC8FF)
    /// Bright, clear emerald for success fills, rings and check marks.
    static let mint = Color(hex: 0x12B886)
    /// Light end of the success gradient (keeps badges lively, not muddy).
    static let mintBright = Color(hex: 0x45E0B0)
    /// Success text/icon tone on pale surfaces (AA contrast on white).
    static let mintDeep = Color(hex: 0x0A7F5C)
    static let amber = Color(hex: 0xF2A13D)
    /// Warning text on pale surfaces.
    static let amberDeep = Color(hex: 0x9A5A06)
    static let red = Color(hex: 0xFF5D6C)
    /// Danger text on pale surfaces.
    static let redDeep = Color(hex: 0xC72A3C)
    static let violet = Color(hex: 0x7C6CFF)
    /// Violet text on pale surfaces.
    static let violetDeep = Color(hex: 0x5948D6)

    static let hairline = Color(hex: 0x3F6FA8).opacity(0.16)
    static let sunken = Color(hex: 0xFFFFFF).opacity(0.42)
}

// MARK: - Typography

enum Typo {
    static func title(_ size: CGFloat = 26) -> Font { .system(size: size, weight: .bold, design: .rounded) }
    static func heading(_ size: CGFloat = 16) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
    static func body(_ size: CGFloat = 13.5) -> Font { .system(size: size, weight: .regular, design: .rounded) }
    static func semibold(_ size: CGFloat = 13.5) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
    static func caption(_ size: CGFloat = 11.5) -> Font { .system(size: size, weight: .medium, design: .rounded) }
    static func mono(_ size: CGFloat = 12) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}

// MARK: - Run-loop helper (also used by self-test)

@discardableResult
func runUntil(timeout: TimeInterval = 8, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

// MARK: - Formatting

enum Fmt {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayTimeZh: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let dayTimeEn: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    static var dayTime: DateFormatter { Loc.lang == .zh ? dayTimeZh : dayTimeEn }

    static func relative(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return L("今天 ", "Today ") + time.string(from: date) }
        if cal.isDateInYesterday(date) { return L("昨天 ", "Yesterday ") + time.string(from: date) }
        return dayTime.string(from: date)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return String(format: "%.0f ms", seconds * 1000) }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        return L(String(format: "%d 分 %02d 秒", Int(seconds) / 60, Int(seconds) % 60),
                 String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60))
    }

    static func truncate(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max)) + "…"
    }
}

// MARK: - Small shared UI helpers

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = state
        v.isEmphasized = false
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blending
        nsView.state = state
    }
}

/// Open an external URL in the default browser.
@MainActor
func openExternal(_ urlString: String) {
    guard let url = URL(string: urlString) else { return }
    NSWorkspace.shared.open(url)
}
