import AppKit
import SwiftUI

// MARK: - Background

struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Palette.skyTop, Palette.skyMid, Palette.skyBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { geo in
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0x8FC2FF).opacity(0.75), .clear], center: .center, startRadius: 8, endRadius: geo.size.width * 0.52))
                        .frame(width: geo.size.width * 1.05, height: geo.size.width * 1.05)
                        .position(x: geo.size.width * 0.08, y: geo.size.height * 0.06)
                        .blur(radius: 26)
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0xBFE3FF).opacity(0.85), .clear], center: .center, startRadius: 8, endRadius: geo.size.width * 0.42))
                        .frame(width: geo.size.width * 0.9, height: geo.size.width * 0.9)
                        .position(x: geo.size.width * 0.95, y: geo.size.height * 0.28)
                        .blur(radius: 30)
                    Circle()
                        .fill(RadialGradient(colors: [Color.white.opacity(0.95), .clear], center: .center, startRadius: 8, endRadius: 200))
                        .frame(width: 420, height: 420)
                        .position(x: geo.size.width * 0.28, y: geo.size.height * 0.92)
                        .blur(radius: 24)
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0x9FD8FF).opacity(0.55), .clear], center: .center, startRadius: 8, endRadius: 170))
                        .frame(width: 360, height: 360)
                        .position(x: geo.size.width * 0.88, y: geo.size.height * 0.86)
                        .blur(radius: 26)
                }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Glass surface modifier

struct GlassSurface: ViewModifier {
    var radius: CGFloat = 24
    var tint: Double = 0.52
    var elevated: Bool = false
    var interactive: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // A lighter white veil keeps the frosted look while letting the
        // underlying sky tint and in-card status colours stay vivid.
        let top = min(0.86, tint + 0.24)
        let bottom = min(0.78, tint * 0.56 + 0.16)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(top), Color.white.opacity(bottom)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    // Specular gloss sits *behind* the content so the frosted
                    // highlight never washes out text, icons or status pills.
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), .clear],
                            startPoint: .topLeading, endPoint: .center
                        )
                    )
                    shape.fill(
                        LinearGradient(
                            colors: [.clear, Palette.blue.opacity(0.08)],
                            startPoint: .center, endPoint: .bottom
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.95),
                            Color.white.opacity(0.48),
                            Palette.blue.opacity(0.26)
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: Palette.blue.opacity(elevated ? 0.20 : 0.10), radius: elevated ? 26 : 15, x: 0, y: elevated ? 16 : 9)
            .shadow(color: Color.black.opacity(0.05), radius: 32, x: 0, y: 20)
    }
}

extension View {
    func glass(radius: CGFloat = 24, tint: Double = 0.52, elevated: Bool = false) -> some View {
        modifier(GlassSurface(radius: radius, tint: tint, elevated: elevated))
    }

    /// Inner sunken field look (text fields, wells).
    func glassWell(radius: CGFloat = 14, focused: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background {
                shape.fill(Color.white.opacity(focused ? 0.72 : 0.62))
                    .overlay(shape.fill(LinearGradient(colors: [Palette.blue.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)))
                    .overlay(shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
            }
            .overlay {
                shape.strokeBorder(
                    focused ? Palette.blue.opacity(0.72) : Palette.blue.opacity(0.20),
                    lineWidth: focused ? 1.6 : 1
                )
            }
            .shadow(color: Palette.blue.opacity(focused ? 0.18 : 0.07), radius: focused ? 10 : 4, x: 0, y: 2)
    }
}

// MARK: - Buttons

struct GlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color? = nil
    var radius: CGFloat = 16
    var hPadding: CGFloat = 18
    var vPadding: CGFloat = 9
    var fontSize: CGFloat = 13.5

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let accent = tint ?? Palette.blue
        configuration.label
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .foregroundStyle(prominent ? Color.white.opacity(isEnabled ? 1 : 0.75) : Palette.ink.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, hPadding)
            .padding(.vertical, vPadding)
            .background {
                ZStack {
                    if prominent {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [accent.opacity(0.86), accent, accent.opacity(0.82)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                )
                            )
                            .opacity(isEnabled ? 1 : 0.45)
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.34), .clear],
                                    startPoint: .top, endPoint: .center
                                )
                            )
                            .opacity(isEnabled ? 1 : 0.4)
                    } else {
                        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LinearGradient(colors: [Color.white.opacity(0.84), Color.white.opacity(0.48)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .opacity(isEnabled ? 1 : 0.5)
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: prominent
                                ? [Color.white.opacity(0.6), Color.white.opacity(0.08)]
                                : [Color.white.opacity(0.95), Palette.blue.opacity(0.22)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(
                color: prominent ? accent.opacity(isEnabled ? 0.38 : 0.12) : Color.black.opacity(0.07),
                radius: configuration.isPressed ? 5 : 14,
                x: 0, y: configuration.isPressed ? 2 : 7
            )
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

struct PlainIconButtonStyle: ButtonStyle {
    var size: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(configuration.isPressed ? 0.8 : 0.45)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1))
            .shadow(color: Palette.blue.opacity(0.10), radius: 6, y: 2)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct LinkPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Palette.blueDeep)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.7 : 0.42)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Segmented glass tabs (sliding lens)

struct GlassSegment<Item: Hashable>: View {
    let items: [Item]
    let label: (Item) -> String
    var icon: ((Item) -> String)? = nil
    @Binding var selection: Item
    var height: CGFloat = 30
    var fontSize: CGFloat = 12
    /// Optional per-item lock (e.g. Drive before opt-in).
    var locked: ((Item) -> Bool)? = nil
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                let isLocked = locked?(item) ?? false
                Button {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) { selection = item }
                } label: {
                    HStack(spacing: 4) {
                        if let icon {
                            Image(systemName: isLocked ? "lock.fill" : icon(item))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text(label(item))
                            .font(.system(size: fontSize, weight: selected ? .semibold : .medium, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundStyle(selected ? Palette.blueDeep : Palette.ink2)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .background {
                        if selected {
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(Color.white.opacity(0.82)))
                                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white, Palette.blue.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                                .shadow(color: Palette.blue.opacity(0.20), radius: 6, x: 0, y: 2)
                                .matchedGeometryEffect(id: "glassLens", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.32)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.75), lineWidth: 1))
    }
}

// MARK: - Toggle

struct GlassToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x54AEFF), Palette.blue], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Color.white.opacity(0.55)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(configuration.isOn ? 0.45 : 0.9), lineWidth: 1))
                    .shadow(color: configuration.isOn ? Palette.blue.opacity(0.32) : Color.black.opacity(0.06), radius: 8, y: 3)
                Circle()
                    .fill(LinearGradient(colors: [.white, Color(hex: 0xEAF3FF)], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.16), radius: 3, x: 0, y: 1)
                    .padding(2.5)
                    .frame(width: 26, height: 26)
            }
            .frame(width: 46, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

// MARK: - Small pieces

struct StatusDot: View {
    var color: Color = Palette.mint
    var pulsing: Bool = false
    @State private var animate = false

    var body: some View {
        ZStack {
            if pulsing {
                Circle().fill(color.opacity(0.35)).frame(width: 16, height: 16)
                    .scaleEffect(animate ? 1.25 : 0.65)
                    .opacity(animate ? 0.0 : 0.9)
            }
            Circle().fill(color).frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 0.8))
        }
        .frame(width: 16, height: 16)
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { animate = true }
        }
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.75))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white, lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.10), radius: 1.5, y: 1)
            )
    }
}

struct MonogramBadge: View {
    let provider: ProviderPreset
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [provider.tint.opacity(0.92), provider.tint.opacity(0.70)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.38), .clear], startPoint: .top, endPoint: .center))
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
            Text(provider.monogram)
                .font(.system(size: size * 0.40, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: provider.tint.opacity(0.30), radius: 7, y: 3)
    }
}

struct PillTag: View {
    let text: String
    /// Foreground (text + icon) tone — use a `*Deep` colour for legibility.
    var tint: Color = Palette.blueDeep
    var icon: String? = nil
    /// Capsule fill/border tone; defaults to `tint` when omitted.
    var backgroundTint: Color? = nil

    var body: some View {
        let bg = backgroundTint ?? tint
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .bold)) }
            Text(text).font(.system(size: 10.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(Capsule().fill(bg.opacity(0.18)))
        .overlay(Capsule().strokeBorder(bg.opacity(0.45), lineWidth: 0.9))
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .foregroundStyle(Palette.ink3)
            .tracking(0.6)
    }
}

// MARK: - Reusable action row (used in settings / permissions)

struct GlassToggleRow: View {
    let title: String
    var subtitle: String = ""
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                if !subtitle.isEmpty {
                    Text(subtitle).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn).toggleStyle(GlassToggleStyle()).labelsHidden()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glass(radius: 18, tint: 0.45)
    }
}

// MARK: - Brand mark

/// Bundled brand artwork generated from Resources/LogoSource.jpg (the feather logo).
enum BrandAssets {
    /// Full-colour squircle mark used in headers and the About pane.
    static let mark: NSImage? = load("BrandMark")
    /// Monochrome feather glyph used as the menu-bar template image.
    static let statusTemplate: NSImage? = {
        guard let img = load("StatusIcon") else { return nil }
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        return img
    }()

    private static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }
}

struct BrandMark: View {
    var size: CGFloat = 30
    var body: some View {
        Group {
            if let img = BrandAssets.mark {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                // Fallback if the bundled artwork is missing.
                RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x6FBBFF), Palette.blue, Color(hex: 0x0E55C8)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        Image(systemName: "leaf.fill")
                            .font(.system(size: size * 0.50, weight: .bold))
                            .foregroundStyle(.white)
                            .rotationEffect(.degrees(-34))
                    )
            }
        }
        .frame(width: size, height: size)
        .shadow(color: Palette.blue.opacity(0.30), radius: max(2, size * 0.20), x: 0, y: max(1, size * 0.09))
    }
}
