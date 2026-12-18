import AppKit
import SwiftUI

/// Full-screen click-through companion layer that shows where the agent would act
/// (dry-run / guide markers). It never intercepts clicks.
@MainActor
final class OverlayCenter: ObservableObject {
    static let shared = OverlayCenter()
    static var disabled = false

    @Published var markers: [ScreenMarker] = []
    private var window: NSWindow?
    private(set) var windowFrame: CGRect = .zero

    func show(point: CGPoint, label: String, style: ScreenMarker.Style, duration: Double = 2.6) {
        if Self.disabled { return }
        ensureWindow()
        let marker = ScreenMarker(point: point, label: label, style: style)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
            markers.append(marker)
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.markers.removeAll { $0.id == marker.id }
            }
            if self.markers.isEmpty { self.window?.orderOut(nil) }
        }
    }

    func clear() {
        markers.removeAll()
        window?.orderOut(nil)
    }

    private func ensureWindow() {
        if window == nil {
            let screen = NSScreen.main ?? NSScreen.screens.first
            let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            windowFrame = frame
            let w = OverlayWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .statusBar
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: OverlayRootView(center: self))
            host.frame = CGRect(origin: .zero, size: frame.size)
            host.autoresizingMask = [.width, .height]
            w.contentView = host
            window = w
        }
        window?.orderFrontRegardless()
    }

    /// Global CG point (origin top-left of primary display) → SwiftUI top-left coordinates in the overlay.
    func localPoint(_ p: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? windowFrame.height
        let x = p.x - windowFrame.minX
        let y = p.y + windowFrame.height + windowFrame.minY - primaryHeight
        return CGPoint(x: x, y: y)
    }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct OverlayRootView: View {
    @ObservedObject var center: OverlayCenter

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(center.markers) { m in
                MarkerBadge(marker: m)
                    .position(center.localPoint(m.point))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

struct MarkerBadge: View {
    let marker: ScreenMarker
    @State private var pulse = false

    private var tint: Color {
        switch marker.style {
        case .dryRun: return Palette.blue
        case .guide: return Palette.mint
        case .confirm: return Palette.amber
        case .done: return Palette.mint
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(pulse ? 0.0 : 0.6), lineWidth: 2)
                .frame(width: 46, height: 46)
                .scaleEffect(pulse ? 1.9 : 0.6)
            Circle().fill(tint.opacity(0.18)).frame(width: 46, height: 46)
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.95), tint.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                .frame(width: 46, height: 46)
            Circle().fill(tint).frame(width: 9, height: 9)
            HStack(spacing: 5) {
                Image(systemName: "cursorarrow").font(.system(size: 10, weight: .bold))
                Text(marker.label).font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(
                Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.white.opacity(0.6)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
            )
            .shadow(color: Palette.blue.opacity(0.25), radius: 10, y: 4)
            .offset(y: -44)
            .fixedSize()
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.25).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
