import AppKit
import SwiftUI

/// NotchMan's look, in one place: so every app reads as part of one object grown out of the notch.
///
/// The rules it follows (from the Dynamic Island and the best Mac notch apps):
/// - The body is pure black at the top, so it fuses with the hardware notch. Color lives lower down, as a faint glow
///   of the current app's accent, never as a flat fill.
/// - Surfaces are lit from above: a soft top-to-bottom gradient and a hairline that is brightest on top.
/// - Shapes nest: an inner card's radius is the outer radius minus the space between them.
/// - One accent per app, used sparingly (the selected dock icon, the selected tab, one primary button).
/// - Text has four levels and nothing else: primary, secondary, tertiary, quaternary.
/// - Motion is springy on the way in and quick and calm on the way out.
public enum NotchStyle {
    // MARK: Text

    public static let primary = Color.white.opacity(0.95)
    public static let secondary = Color.white.opacity(0.62)
    public static let tertiary = Color.white.opacity(0.40)
    public static let quaternary = Color.white.opacity(0.22)

    // MARK: Surfaces

    /// A resting surface (cards, fields).
    public static let fill = Color.white.opacity(0.06)
    /// Hovered.
    public static let fillHover = Color.white.opacity(0.10)
    /// Selected or pressed.
    public static let fillSelected = Color.white.opacity(0.15)
    /// Hairlines and dividers.
    public static let hairline = Color.white.opacity(0.08)

    /// A card's fill: a touch brighter at the top, like light falling from the menu bar.
    public static let cardFill = LinearGradient(colors: [.white.opacity(0.075), .white.opacity(0.04)],
                                                startPoint: .top, endPoint: .bottom)
    /// A card's edge: catches the light on top, fades out below.
    public static let cardEdge = LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.03)],
                                                startPoint: .top, endPoint: .bottom)

    // MARK: Shape

    /// The open notch's bottom corners.
    public static let shellRadius: CGFloat = 28
    /// Cards inside the open notch (the shell's radius less the inset around them, so the curves run parallel).
    public static let cardRadius: CGFloat = 14
    /// Rows and fields inside cards.
    public static let rowRadius: CGFloat = 9

    // MARK: Motion

    /// Opening: a little overshoot, like the Dynamic Island.
    public static let open = Animation.spring(response: 0.42, dampingFraction: 0.78)
    /// Closing: no bounce, slightly quicker.
    public static let close = Animation.spring(response: 0.34, dampingFraction: 1)
    /// Selection moving (tabs, dock), hover and press.
    public static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)

    // MARK: Accents

    /// Each app's accent, by app id. Soft, saturated colors that read on black.
    public static func accent(for appID: String) -> Color {
        switch appID {
        case "today": Color(red: 1.00, green: 0.66, blue: 0.30)
        case "calendar": Color(red: 1.00, green: 0.42, blue: 0.40)
        case "tasks": Color(red: 0.38, green: 0.70, blue: 1.00)
        case "jobs": Color(red: 0.36, green: 0.86, blue: 0.60)
        case "chat": Color(red: 0.86, green: 0.56, blue: 1.00)
        case "nowplaying": Color(red: 1.00, green: 0.42, blue: 0.62)
        case "shelf": Color(red: 0.36, green: 0.84, blue: 0.86)
        case "clock": Color(red: 1.00, green: 0.80, blue: 0.32)
        default: Color(red: 0.62, green: 0.66, blue: 1.00)
        }
    }
}

// MARK: - Environment

private struct NotchAccentKey: EnvironmentKey {
    static let defaultValue = Color.white
}

public extension EnvironmentValues {
    /// The accent of the app on screen (set by the engine around each app's view).
    var notchAccent: Color {
        get { self[NotchAccentKey.self] }
        set { self[NotchAccentKey.self] = newValue }
    }
}

// MARK: - Cards

public extension View {
    /// A lit, hairline-edged card. `radius` defaults to the one that nests inside the open notch.
    func notchCard(radius: CGFloat = NotchStyle.cardRadius) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(NotchStyle.cardFill)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(NotchStyle.cardEdge, lineWidth: 0.5)
                }
        }
    }

    /// A quiet field background (search boxes, composers).
    func notchField(radius: CGFloat = NotchStyle.rowRadius) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(NotchStyle.fill)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(NotchStyle.hairline, lineWidth: 0.5)
                }
        }
    }
}

// MARK: - Buttons

/// A capsule button. `.primary` glows in the app's accent; `.secondary` is a quiet frosted pill;
/// `.ghost` has no background until hovered.
public struct NotchPillButtonStyle: ButtonStyle {
    public enum Kind: Sendable { case primary, secondary, ghost }
    let kind: Kind
    let isOn: Bool

    public init(_ kind: Kind = .secondary, isOn: Bool = false) {
        self.kind = kind
        self.isOn = isOn
    }

    public func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind, isOn: isOn)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let kind: Kind
        let isOn: Bool
        @Environment(\.notchAccent) private var accent
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .foregroundStyle(foreground)
                .background { background }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .animation(NotchStyle.snappy, value: configuration.isPressed)
                .animation(NotchStyle.snappy, value: hovering)
                .onHover { hovering = $0 }
        }

        private var foreground: Color {
            switch kind {
            case .primary: .black.opacity(0.85)
            case .secondary: isOn ? NotchStyle.primary : NotchStyle.primary.opacity(hovering ? 1 : 0.9)
            case .ghost: hovering || isOn ? NotchStyle.primary : NotchStyle.secondary
            }
        }

        @ViewBuilder private var background: some View {
            switch kind {
            case .primary:
                Capsule()
                    .fill(accent)
                    .overlay {
                        Capsule().fill(LinearGradient(colors: [.white.opacity(0.28), .clear],
                                                      startPoint: .top, endPoint: .bottom))
                    }
                    .brightness(hovering ? 0.06 : 0)
                    .shadow(color: accent.opacity(0.35), radius: hovering ? 8 : 5, y: 1)
            case .secondary:
                Capsule()
                    .fill(isOn ? NotchStyle.fillSelected : hovering ? NotchStyle.fillHover : NotchStyle.fill)
                    .overlay { Capsule().strokeBorder(NotchStyle.cardEdge, lineWidth: 0.5) }
            case .ghost:
                Capsule().fill(isOn ? NotchStyle.fillSelected : hovering ? NotchStyle.fill : .clear)
            }
        }
    }
}

/// A round icon button: secondary until hovered, then it lights up on a soft disc.
public struct NotchIconButtonStyle: ButtonStyle {
    let size: CGFloat
    let isOn: Bool

    public init(size: CGFloat = 24, isOn: Bool = false) {
        self.size = size
        self.isOn = isOn
    }

    public func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration, size: size, isOn: isOn)
    }

    private struct IconBody: View {
        let configuration: Configuration
        let size: CGFloat
        let isOn: Bool
        @Environment(\.notchAccent) private var accent
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.5, weight: .medium))
                .foregroundStyle(isOn ? accent : hovering ? NotchStyle.primary : NotchStyle.secondary)
                .frame(width: size, height: size)
                .background {
                    Circle().fill(isOn ? accent.opacity(0.18) : hovering ? NotchStyle.fillHover : .clear)
                }
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(NotchStyle.snappy, value: configuration.isPressed)
                .animation(NotchStyle.snappy, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

public extension ButtonStyle where Self == NotchPillButtonStyle {
    static var notchPill: NotchPillButtonStyle { NotchPillButtonStyle() }
    static var notchPrimary: NotchPillButtonStyle { NotchPillButtonStyle(.primary) }
    static var notchGhost: NotchPillButtonStyle { NotchPillButtonStyle(.ghost) }
}

public extension ButtonStyle where Self == NotchIconButtonStyle {
    static var notchIcon: NotchIconButtonStyle { NotchIconButtonStyle() }
}

// MARK: - Tabs

/// A segmented switcher whose selection slides between tabs. Each tab may carry a small mark (a dot or spinner).
public struct NotchTabs<ID: Hashable>: View {
    public struct Tab {
        public let id: ID
        public let title: String
        public let mark: AnyView?
        public let help: String?

        public init(_ id: ID, _ title: String, help: String? = nil) {
            self.id = id
            self.title = title
            self.mark = nil
            self.help = help
        }

        public init<Mark: View>(_ id: ID, _ title: String, help: String? = nil, @ViewBuilder mark: () -> Mark) {
            self.id = id
            self.title = title
            self.mark = AnyView(mark())
            self.help = help
        }
    }

    let tabs: [Tab]
    let selection: ID?
    let select: (ID) -> Void
    @Namespace private var namespace

    /// `selection` nil shows no tab selected (e.g. while another view covers the tabs' content).
    public init(_ tabs: [Tab], selection: ID?, select: @escaping (ID) -> Void) {
        self.tabs = tabs
        self.selection = selection
        self.select = select
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs.indices, id: \.self) { index in
                let tab = tabs[index]
                let selected = tab.id == selection
                Button { withAnimation(NotchStyle.snappy) { select(tab.id) } } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                        if let mark = tab.mark { mark }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(selected ? NotchStyle.primary : NotchStyle.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background {
                        if selected {
                            Capsule()
                                .fill(NotchStyle.fillSelected)
                                .overlay { Capsule().strokeBorder(NotchStyle.cardEdge, lineWidth: 0.5) }
                                .matchedGeometryEffect(id: "selection", in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tab.help ?? tab.title)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.04)))
    }
}

// MARK: - Bits

/// A small status dot with a soft halo, so it reads as light rather than paint.
public struct NotchDot: View {
    let color: Color
    let size: CGFloat

    public init(_ color: Color, size: CGFloat = 6) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.7), radius: size * 0.6)
    }
}

/// A hairline divider that fades out at both ends.
public struct NotchDivider: View {
    let axis: Axis

    public init(_ axis: Axis = .horizontal) {
        self.axis = axis
    }

    public var body: some View {
        let gradient = LinearGradient(colors: [.clear, NotchStyle.hairline.opacity(1.6), .clear],
                                      startPoint: axis == .horizontal ? .leading : .top,
                                      endPoint: axis == .horizontal ? .trailing : .bottom)
        Rectangle()
            .fill(gradient)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
    }
}

// MARK: - Artwork color

public enum ArtworkColor {
    /// The color an image glows with: an average of its pixels that favors vivid ones over greys and blacks,
    /// lifted so it reads on black. Nil when the image can't be read.
    public static func vivid(from data: Data) -> Color? {
        guard let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 12
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in 0..<(side * side) {
            let pr = Double(pixels[i * 4]) / 255, pg = Double(pixels[i * 4 + 1]) / 255, pb = Double(pixels[i * 4 + 2]) / 255
            let high = max(pr, pg, pb), low = min(pr, pg, pb)
            let saturation = high > 0 ? (high - low) / high : 0
            let weight = 0.05 + saturation * saturation * high
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        let average = NSColor(deviceRed: r / total, green: g / total, blue: b / total, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(1, saturation * 1.15), brightness: max(brightness, 0.75))
    }
}

/// A short uppercase label over a group of rows.
public struct NotchSectionLabel: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(NotchStyle.tertiary)
    }
}
