import AppKit
import SwiftUI
import Testing
import Voice
import NotchKit
@testable import NotchEngine

/// Counts how often the app's native view is put on screen and resized (a terminal reflows on each).
@MainActor private final class ViewLog {
    var made = 0
    var sizes: [CGSize] = []
}

private struct NativeContent: NSViewRepresentable {
    let log: ViewLog
    final class Content: NSView {
        var log: ViewLog?
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if let log, log.sizes.last != size { log.sizes.append(size) }
        }
    }
    func makeNSView(context: Context) -> Content {
        log.made += 1
        let view = Content()
        view.log = log
        return view
    }
    func updateNSView(_ view: Content, context: Context) {}
}

@MainActor @Observable
private final class TallApp: NotchApp {
    let id = "agents"
    let name = "Agents"
    let iconSystemName = "terminal"
    let expandedHeight: CGFloat = 458
    let expandedWidth: CGFloat = 720
    @ObservationIgnored let log = ViewLog()
    func activate(context: NotchContext) {}
    func makeExpandedView() -> AnyView { AnyView(NativeContent(log: log)) }
}

/// Clicking away while a spoken task runs closes the notch. The voice panel has to be what fades out: swapping in the
/// app underneath (Agents with a live terminal) on the way out built and laid it out just to throw it away, which
/// froze the notch for seconds, still on screen, each time.
@MainActor @Suite(.serialized) struct VoiceClosingTests {
    @Test func closingOnTheVoicePanelNeverBuildsTheAppUnderneath() async throws {
        let app = TallApp()
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     notchSize: CGSize(width: 185, height: 32), centerX: 756, hasNotch: true)
        let model = NotchViewModel(apps: [app], geometry: geometry)
        let voice = VoiceSession()
        let hold = AsyncStream<Void>.makeStream()
        voice.pending = { [] }
        voice.jev = { _, _ in nil }
        voice.commands = { _ in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { progress in
                progress(ToolStep(title: "Running a command", detail: "gh repo list", index: 1).encoded)
                for await _ in hold.stream { break }
                return "Done."
            })])
        }
        model.voiceHasResult = { voice.hasResult }
        model.opensOnVoice = { voice.showsOnReopen }
        model.onClosed = { voice.continueInBackground() }
        // Off every screen: it only has to be laid out.
        let panel = NotchPanel(contentRect: CGRect(x: -5000, y: 0, width: 780, height: 560))
        panel.contentView = FirstMouseHostingView(rootView: NotchRootView(
            model: model, commandBar: CommandBarModel(), voice: voice, capture: VoiceCapture(),
            openSettings: {}, openCommandBar: {}, closeCommandBar: {}))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); hold.continuation.yield() }

        voice.handle("clone my repo")
        model.isVoiceShown = true
        model.expand()
        try await Task.sleep(for: .milliseconds(700))
        #expect(app.log.made == 0)

        for _ in 0..<2 {
            model.clickedOutside(at: CGPoint(x: 200, y: 200))
            #expect(model.state == .collapsed && voice.phase == .working && voice.inBackground)
            #expect(!model.isVoiceShown)
            try await Task.sleep(for: .milliseconds(700))
            #expect(app.log.made == 0, "built the app on the way out; laid out at \(app.log.sizes)")
            // Hovering brings the voice panel back.
            model.expand()
            #expect(model.isVoiceShown)
            voice.cameBack()
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(model.expandedSize.width == NotchViewModel.voiceSize.width)

        // Closed on the voice panel, then opened on the app: the app shows, at its own size.
        model.clickedOutside(at: CGPoint(x: 200, y: 200))
        voice.cancel()
        model.expand()
        #expect(model.expandedSize.width == 720)
        try await Task.sleep(for: .milliseconds(700))
        #expect(app.log.made == 1)
    }
}
