import SwiftUI
import NotchKit
import Voice

struct NotchRootView: View {
    let model: NotchViewModel
    let commandBar: CommandBarModel
    let voice: VoiceSession
    let capture: VoiceCapture
    let openSettings: () -> Void
    let openCommandBar: () -> Void
    let closeCommandBar: () -> Void
    /// The voice panel's ✕: stops it and puts the answer away.
    var closeVoice: () -> Void = {}
    /// The voice chip in the top row: back to the answer you switched away from.
    var showVoice: () -> Void = {}

    var body: some View {
        let shape = NotchShape(topRadius: model.topCornerRadius, bottomRadius: model.bottomCornerRadius)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch model.state {
                case .collapsed:
                    collapsedContent
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                case .expanded:
                    // Laid out at full expanded size so it never reflows while the shape animates;
                    // the shrinking shape clips it and it fades out quickly on close.
                    expandedContent
                        .frame(width: model.expandedSize.width, height: model.expandedSize.height, alignment: .top)
                        .transition(.asymmetric(
                            // Waits until the shape is mostly open, so nothing shows before there's room for it.
                            insertion: .emerge.animation(.easeOut(duration: 0.2).delay(NotchViewModel.openContentDelay)),
                            removal: .opacity.animation(.easeOut(duration: 0.1))
                        ))
                }
            }
            .frame(width: model.shapeSize.width, height: model.shapeSize.height, alignment: .top)
            // No focus rings on the notch's buttons (with Full Keyboard Access on, taking the keyboard drew them).
            .focusEffectDisabled()
            // Native views inside (scroll views, text fields, web views) ignore a shape's mask but respect a
            // rectangular clip, so clip to the frame first; then the shape rounds the corners of everything else.
            .clipped()
            .compositingGroup()
            .clipShape(shape)
            .background(
                ShellBackground(shape: shape, accent: accent, isOpen: model.state == .expanded,
                                notchHeight: model.geometry.notchSize.height)
            )
            .offset(x: model.shapeOffsetX)
            .animation(model.shapeAnimation, value: model.shapeSize)
            .animation(model.shapeAnimation, value: model.shapeOffsetX)
            .scaleEffect(model.pulsing ? 1.08 : 1, anchor: .top)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .environment(\.notchAccent, accent)
    }

    /// The color of whatever is on screen: the selected app's, or the voice's while you talk.
    private var accent: Color {
        if model.showsVoicePanel { return NotchStyle.accent(for: "voice") }
        return model.selectedApp?.accentColor ?? NotchStyle.accent(for: model.selectedAppID)
    }

    @ViewBuilder
    private var collapsedContent: some View {
        let layout = model.collapsedLayout
        if let transient = model.transient {
            TransientView(transient: transient, sideWidth: model.transientSideWidth,
                          notchWidth: model.geometry.notchSize.width)
                .padding(.horizontal, model.topCornerRadius)
                .frame(maxHeight: .infinity)
        } else if !layout.isEmpty {
            HStack(spacing: 0) {
                // Left side, outer edge → notch. Chips hug the notch side of their slot so gaps stay even.
                HStack(spacing: model.activitySpacing) {
                    ForEach(layout.left.reversed(), id: \.id) { entry in
                        chipSlot(entry)
                    }
                    if let split = layout.split?.activity {
                        (split.leading ?? AnyView(EmptyView()))
                            .frame(width: model.splitSideWidth, alignment: .leading)
                    }
                }
                .padding(.leading, layout.leftWidth > 0 ? model.activityEdgeInset : 0)
                .frame(width: layout.leftWidth, alignment: .trailing)

                Color.clear.frame(width: model.geometry.notchSize.width)

                // Right side, notch → outer edge.
                HStack(spacing: model.activitySpacing) {
                    if let split = layout.split?.activity {
                        (split.trailing ?? AnyView(EmptyView()))
                            .frame(width: model.splitSideWidth, alignment: .trailing)
                    }
                    ForEach(layout.right, id: \.id) { entry in
                        chipSlot(entry)
                    }
                }
                .padding(.trailing, layout.rightWidth > 0 ? model.activityEdgeInset : 0)
                .frame(width: layout.rightWidth, alignment: .leading)
            }
            .padding(.horizontal, model.topCornerRadius)
            .frame(maxHeight: .infinity)
            .onPreferenceChange(ChipWidthKey.self) { widths in
                MainActor.assumeIsolated {
                    for (id, width) in widths where abs((model.chipWidths[id] ?? 0) - width) > 0.5 {
                        model.chipWidths[id] = width
                    }
                }
            }
        }
    }

    /// A chip at its natural width (reported up so the notch can fit it exactly).
    private func chipSlot(_ entry: NotchViewModel.ActivityEntry) -> some View {
        entry.activity.chip
            .fixedSize()
            .background(GeometryReader { proxy in
                Color.clear.preference(key: ChipWidthKey.self, value: [entry.id: proxy.size.width])
            })
            .frame(width: model.chipWidth(entry.id), height: model.geometry.notchSize.height)
            .clipped()
    }

    /// The dock row stays while you talk to it, so the rest of the notch is a click away; the voice panel takes the
    /// app's place below it.
    private var expandedContent: some View {
        VStack(spacing: 0) {
            topRow
            if model.showsVoicePanel {
                VoicePanel(session: voice, capture: capture, close: closeVoice)
                    .transition(.opacity)
            } else {
                appContent
            }
        }
        .padding(.horizontal, model.expandedSideInset)
        .padding(.bottom, model.expandedBottomPadding)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var topRow: some View {
            // Top row sits beside the physical notch; the center stays empty.
            HStack(spacing: 0) {
                DockView(model: model)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: model.geometry.notchSize.width)
                // Just two controls: the dock already says which app this is, and "keep open" lives in the menu
                // (a pin shows here only while it's on, to turn it off).
                HStack(spacing: 4) {
                    if voice.hasResult && !model.showsVoicePanel {
                        VoiceChip(working: voice.phase == .working, action: showVoice)
                    }
                    if model.isPinned { PinButton(model: model) }
                    Button(action: openCommandBar) {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.notchIcon)
                    .help("Find anything, or say what to do (⌥Space)")
                    EngineMenu(model: model, openSettings: openSettings)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: model.geometry.notchSize.height)
            // Above the app's content, so dock name labels can hang over it.
            .zIndex(1)
    }

    @ViewBuilder private var appContent: some View {
            if let app = model.selectedApp {
                app.makeExpandedView()
                    // Buttons an app leaves unstyled get the notch's pill instead of the system's bezel.
                    .buttonStyle(.notchPill)
                    .id(app.id)
                    // Switching apps: the old one goes at once and the new one waits, hidden, until the shape has
                    // grown to fit it (its lists and fields are native views, which a growing shape can't clip),
                    // then fades in. Kept out of the shape's own animation, which would otherwise cross-fade them.
                    .opacity(model.appContentRevealed ? 1 : 0)
                    .transition(.identity)
                    .transaction(value: model.selectedAppID) { $0.animation = nil }
                    .frame(maxWidth: .infinity)
                    .frame(height: app.expandedHeight)
                    .padding(.top, 6)
                    .overlay {
                        if model.isLauncherOpen {
                            AppLauncher(model: model)
                                .padding(.top, 6)
                                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                        } else if model.isCommandBarShown {
                            CommandBarView(bar: commandBar, close: closeCommandBar)
                                .transition(.opacity)
                        }
                    }
            }
    }
}

/// The spoken answer you switched away from, waiting in the top row: click to see it again.
private struct VoiceChip: View {
    let working: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: working)
        }
        .buttonStyle(NotchIconButtonStyle(isOn: true))
        .environment(\.notchAccent, NotchStyle.accent(for: "voice"))
        .help(working ? "Still working on what you said" : "What you asked, and the answer")
    }
}

/// The black body of the notch. Closed it's just black, like the hardware. Open, it stays pure black where it
/// meets the notch and picks up light lower down: a faint glow of the app's accent from the bottom, a hairline edge
/// that catches it, and a soft shadow lifting it off the window behind.
private struct ShellBackground: View {
    let shape: NotchShape
    let accent: Color
    let isOpen: Bool
    let notchHeight: CGFloat

    var body: some View {
        shape
            .fill(.black)
            .overlay {
                if isOpen {
                    GeometryReader { proxy in
                        let size = proxy.size
                        ZStack {
                            // The accent, rising from the bottom edge and gone well before the top.
                            EllipticalGradient(colors: [accent.opacity(0.34), accent.opacity(0.11), .clear],
                                               center: .bottom, startRadiusFraction: 0, endRadiusFraction: 0.7)
                                .frame(width: size.width * 1.2, height: size.height * 1.1)
                                .position(x: size.width / 2, y: size.height * 0.95)
                            // A whisper of lift under the top row, so the body isn't flat.
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .white.opacity(0.025), location: 0.45),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .clipShape(shape)
                    }
                    .transition(.opacity)
                }
            }
            .overlay {
                if isOpen {
                    GeometryReader { proxy in
                        let top = min(0.6, notchHeight / max(proxy.size.height, 1))
                        shape.stroke(
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .clear, location: top),
                                                   .init(color: .white.opacity(0.07), location: 0.7),
                                                   .init(color: accent.opacity(0.28), location: 1)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.45), value: accent)
            .shadow(color: .black.opacity(isOpen ? 0.55 : 0), radius: isOpen ? 22 : 0, y: isOpen ? 10 : 0)
    }
}

private struct Emerge: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.97 : 1, anchor: .top)
    }
}

extension AnyTransition {
    /// Content rising out of the notch: fades in, settling from slightly small.
    static var emerge: AnyTransition {
        .modifier(active: Emerge(active: true), identity: Emerge(active: false))
    }
}

/// A HUD beside the collapsed notch: icon on the left wing, a level bar or text on the right.
private struct TransientView: View {
    let transient: NotchTransient
    let sideWidth: CGFloat
    let notchWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: transient.systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(transient.tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: sideWidth, alignment: .center)
            Color.clear.frame(width: notchWidth)
            Group {
                if let level = transient.level {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule().fill(transient.tint).frame(width: proxy.size.width * level)
                        }
                    }
                    .frame(height: 5)
                    .animation(.easeOut(duration: 0.12), value: level)
                } else if let text = transient.text {
                    Text(text)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(transient.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.horizontal, 12)
            .frame(width: sideWidth)
        }
    }
}

/// Keeps the notch open while the mouse is elsewhere (e.g. reading a long reply).
private struct PinButton: View {
    @Bindable var model: NotchViewModel

    var body: some View {
        Button { model.isPinned.toggle() } label: {
            Image(systemName: "pin.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .rotationEffect(.degrees(45))
        }
        .buttonStyle(.plain)
        .help("Kept open — click to let it close when the mouse leaves")
    }
}

private struct EngineMenu: View {
    @Bindable var model: NotchViewModel
    let openSettings: () -> Void

    var body: some View {
        Menu {
            Toggle("Keep Open", isOn: $model.isPinned)
            Button("Settings…", action: openSettings)
            Divider()
            Button("Quit NotchMan") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NotchStyle.secondary)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct ChipWidthKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}
