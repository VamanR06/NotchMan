import AppKit
import os
import SwiftUI
import WebKit
import NotchKit
import Voice

/// Owns the notch windows (one per display) and hosts the registered apps.
@MainActor
public final class NotchEngine {
    /// The apps in the dock, in order. Generated notch apps are added and removed while NotchMan runs.
    public private(set) var apps: [any NotchApp]
    /// More things the command bar can find and do, besides the apps' own (e.g. making a new notch app).
    public var commandProviders: [@MainActor (String) -> NotchCommands] = []

    /// When on, every display gets a notch (a virtual one where there's no hardware notch).
    static let allDisplaysKey = "showNotchOnAllDisplays"

    /// One notch window per display.
    private final class ScreenNotch {
        let model: NotchViewModel
        let panel: NotchPanel

        init(model: NotchViewModel, panel: NotchPanel) {
            self.model = model
            self.panel = panel
        }
    }

    private var notches: [CGDirectDisplayID: ScreenNotch] = [:]
    static let log = Logger(subsystem: "com.notchman", category: "engine")
    /// One command bar, shown on whichever notch opened it.
    let commandBar = CommandBarModel()
    private var settings: SettingsWindowController
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var notifications: NotificationRouter?
    private var hotKey: HotKey?
    /// Tap ⌥Space for the bar, hold it to talk.
    private var hold = HoldToTalk()
    private var holdTimer: Task<Void, Never>?
    private let capture = VoiceCapture()
    /// What you said and what came of it (see `VoiceSession`).
    let voice = VoiceSession()
    /// The notch showing the current spoken request.
    private weak var voiceModel: NotchViewModel?
    /// The live transcript while you hold the shortcut.
    private var liveTask: Task<Void, Never>?
    /// After the wake word alone: waiting for the request (cancelled after a few seconds of nothing).
    private var wakeArmed: Task<Void, Never>?
    private var talkTask: Task<Void, Never>?
    private var huds: SystemHUDs?
    private var dragTimer: Timer?
    /// The drag pasteboard's change count when the mouse button went down; a change means a new drag.
    private var dragChangeCount = 0
    private var mouseWasDown = false
    /// What happened in your sessions, said when it's quiet.
    private let updates = SpokenUpdates()

    /// Prompts from outside the apps (notch-app authoring), listed in Settings → Prompts after the apps' own.
    public var extraPrompts: [EditablePrompt] = []

    public init(apps: [any NotchApp]) {
        self.apps = apps
        self.settings = SettingsWindowController(apps: apps)
        settings.extraPrompts = { [weak self] in self?.extraPrompts ?? [] }
    }

    public func start() {
        commandBar.commands = { [weak self] query in self?.commands(for: query) ?? .none }
        commandBar.onRun = { [weak self] appID in self?.commandRan(revealing: appID) }
        notifications = NotificationRouter { [weak self] appID, payload in
            // An action button (Allow, Deny) is handled in the background; a click brings the app up.
            self?.deliver(NotchMessage(name: NotchMessage.notificationOpenedName, payload: payload), to: appID,
                          reveal: payload["action"] == nil)
        }
        // "Ask ChatGPT / Claude / Muse" menus anywhere in the notch go to the Chat app.
        AskAI.shared.deliver = { [weak self] message in self?.deliver(message, to: "chat") }
        apps.forEach(activate)

        rebuildNotches()
        installMouseMonitors()
        hotKey = HotKey { [weak self] pressed in self?.hotKeyEvent(pressed: pressed) }
        voice.commands = { [weak self] query in self?.commands(for: query) ?? .none }
        voice.present = { [weak self] presentation in self?.presentVoice(presentation) }
        NotchSpeech.shared.speak = { text in if Speaker.isEnabled { Speaker.shared.speak(text) } }
        NotchSpeech.shared.begin = { if Speaker.isEnabled { Speaker.shared.begin() } }
        NotchSpeech.shared.add = { text in if Speaker.isEnabled { Speaker.shared.enqueue(text) } }
        updates.isBusy = { [weak self] kind in
            guard let self else { return true }
            if Speaker.shared.isSpeaking || self.capture.isRecording || self.hold.isDown || self.utteranceOpen { return true }
            switch self.voice.phase {
            case .listening, .transcribing: return true
            // An answer is on its way; only something that's waiting on you is worth saying meanwhile.
            case .working: return kind != .asks
            default: return false
            }
        }
        updates.say = { Speaker.shared.speak($0) }
        SpokenSessions.shared.announce = { [weak self] update in
            guard let self, VoiceSettings.isEnabled, Speaker.isEnabled, Transcriber.isDownloaded else { return }
            if update.kind != .reply {
                guard SpokenSessions.saysUpdates else { return }
                if update.kind == .done, self.voice.focused?.id == update.sessionID { return }
            }
            self.updates.add(update)
        }
        hotKey?.update()
        MainThreadWatchdog.shared.start()
        huds = SystemHUDs { [weak self] transient in self?.showTransient(transient) }
        huds?.start()
        // Load the voice models now so the first time you hold ⌥Space doesn't wait for them.
        if VoiceSettings.isEnabled {
            Task {
                if Transcriber.isDownloaded { try? await Transcriber.shared.prepare() }
                // Kokoro downloads the first time (about 425 MB) once you're set up to talk.
                if Speaker.isEnabled, Speaker.usesKokoro, Transcriber.isDownloaded {
                    try? await KokoroVoice.shared.prepare()
                }
            }
        }
        WakeListener.shared.onPhrase = { [weak self] id, samples, continues in self?.wakePhrase(id, samples, continues: continues) }
        WakeListener.shared.onPartial = { [weak self] id, samples in self?.wakePartial(id, samples) }
        WakeListener.shared.onStart = { [weak self] id in self?.wakeStart(id) }
        voice.onFollowUp = { [weak self] in self?.listenForFollowUp() }
        NotchSpeech.shared.onChatFollowUp = { [weak self] service in
            guard let self else { return }
            self.voice.chatAsked(service: service, Speaker.shared.transcript)
            self.listenForFollowUp()
        }
        updateWakeListener()
        watchDecisionsForBackgroundTask()
        watchBackgroundTask()
        huds?.waitForAccessibility()
        NotchFocus.startWatchingPopups { $0 is NotchPanel }

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildNotches() }
        })
        // Keep the notch open while one of its menus is showing.
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.notches.values.forEach { $0.model.isMenuOpen = open } }
            })
        }
        // File pickers and alerts opened from the notch go above it; at their usual level they'd open underneath.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { note in
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated {
                guard let window = object as? NSWindow, Self.isDialog(window) else { return }
                window.level = NotchPanel.aboveNotch
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuildNotches()
                self?.hotKey?.update()
                self?.updateWakeListener()
            }
        })
    }


    /// Starts an app with its context (storage, notifications, messages to other apps, …).
    private func activate(_ app: any NotchApp) {
        let appID = app.id
        let context = NotchContext(
            appID: appID,
            attention: { [weak self] attention in self?.attentionTarget?.handleAttention(attention, from: appID) },
            openSettings: { [weak self] in self?.showSettings(appID: appID) },
            send: { [weak self] message, target, reveal in self?.deliver(message, to: target, reveal: reveal) },
            isVisible: { [weak self] in
                self?.notches.values.contains { $0.model.state == .expanded && $0.model.selectedAppID == appID } ?? false
            },
            notify: { [weak self] notification in self?.notifications?.post(appID: appID, notification) },
            withdrawNotification: { [weak self] id in self?.notifications?.withdraw(appID: appID, id: id) },
            holdOpen: { [weak self] hold in
                self?.notches.values.forEach { notch in
                    if hold { notch.model.heldApps.insert(appID) } else { notch.model.heldApps.remove(appID) }
                }
            },
            transient: { [weak self] transient in self?.showTransient(transient) }
        )
        app.activate(context: context)
    }

    /// Adds an app to the end of the dock (a generated notch app), started and ready.
    public func add(_ app: any NotchApp) {
        guard !apps.contains(where: { $0.id == app.id }) else { return }
        activate(app)
        apps.append(app)
        appsChanged()
    }

    /// Takes an app out of the dock and stops it.
    public func remove(appID: String) {
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }
        apps.remove(at: index).deactivate()
        appsChanged()
    }

    /// Shows `appID` in the notch on the cursor's screen, opening it if needed.
    public func reveal(appID: String) {
        guard let model = attentionTarget, apps.contains(where: { $0.id == appID }) else { return }
        model.select(appID)
        if model.state == .collapsed { model.expand() }
    }

    private func appsChanged() {
        for notch in notches.values {
            notch.model.apps = apps
            layout(notch)
        }
    }

    /// Opens Settings and closes the notch, which would otherwise cover the window (it floats above the menu bar).
    public func showSettings(appID: String? = nil) {
        settings.show(appID: appID)
        notches.values.filter { $0.model.state == .expanded }.forEach { $0.model.collapse() }
    }

    /// An open/save panel or a modal alert.
    static func isDialog(_ window: NSWindow) -> Bool {
        guard !(window is NotchPanel) else { return false }
        return window is NSSavePanel || NSApp.modalWindow === window || window.level == .modalPanel
    }

    public func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        apps.forEach { $0.deactivate() }
    }

    private var showsOnAllDisplays: Bool {
        UserDefaults.standard.object(forKey: Self.allDisplaysKey) as? Bool ?? true
    }

    /// Creates, updates or removes notch windows to match the connected displays.
    private func rebuildNotches() {
        rebuilding.run { [weak self] in self?.matchNotchesToDisplays() }
    }

    private let rebuilding = OneAtATime()

    private func matchNotchesToDisplays() {
        let screens: [NSScreen]
        if showsOnAllDisplays {
            screens = NSScreen.screens
        } else {
            screens = NotchGeometry.current().map { [$0.0] } ?? []
        }

        var wanted: Set<CGDirectDisplayID> = []
        for screen in screens {
            guard let id = screen.displayID else { continue }
            wanted.insert(id)
            let geometry = NotchGeometry(screen: screen)
            if let existing = notches[id] {
                if existing.model.geometry != geometry {
                    existing.model.geometry = geometry
                    layout(existing)
                }
            } else {
                notches[id] = makeNotch(geometry: geometry)
            }
        }
        for (id, notch) in notches where !wanted.contains(id) {
            notch.model.collapse()
            notch.panel.orderOut(nil)
            notch.panel.close()
            notches[id] = nil
        }
        // Any notch window not in the list (a display that came back under a new id) goes too.
        let kept = Set(notches.values.map { ObjectIdentifier($0.panel) })
        for panel in NSApp.windows.compactMap({ $0 as? NotchPanel }) where !kept.contains(ObjectIdentifier(panel)) && panel.isVisible {
            Self.log.notice("Closing a notch window no display uses any more (#\(panel.windowNumber, privacy: .public))")
            panel.orderOut(nil)
            panel.close()
        }
        Self.log.notice("Notch windows: \(self.notches.map { "display \($0.key) at \($0.value.panel.frame)" }.joined(separator: ", "), privacy: .public)")
    }

    private func makeNotch(geometry: NotchGeometry) -> ScreenNotch {
        let model = NotchViewModel(apps: apps, geometry: geometry)
        let panel = NotchPanel(contentRect: .zero)
        let root = NotchRootView(model: model, commandBar: commandBar, voice: voice, capture: capture,
                                 openSettings: { [weak self] in self?.showSettings() },
                                 openCommandBar: { [weak self, weak model] in
                                     guard let self, let model else { return }
                                     self.openCommandBar(on: model)
                                 },
                                 closeCommandBar: { [weak self, weak model] in
                                     guard let self, let model else { return }
                                     self.closeCommandBar(on: model)
                                 },
                                 closeVoice: { [weak self, weak model] in
                                     guard let self, let model else { return }
                                     self.closeVoice(on: model)
                                 },
                                 showVoice: { [weak self, weak model] in
                                     guard let self, let model else { return }
                                     self.showVoice(on: model)
                                 })
        panel.contentView = FirstMouseHostingView(rootView: root)
        panel.ignoresMouseEvents = true
        let notch = ScreenNotch(model: model, panel: panel)
        // One notch, shown on every display: a new display's notch starts on what the others show, a change on
        // any of them goes to all, and opening one closes the rest (only one is ever open).
        if let other = notches.values.first?.model {
            model.adopt(selectedAppID: other.selectedAppID, isPinned: other.isPinned)
        }
        model.onSharedChange = { [weak self] changed in self?.syncNotches(from: changed) }
        model.onExpand = { [weak self] opened in
            self?.closeNotches(except: opened)
            self?.reopenVoiceIfNeeded(on: opened)
        }
        model.chooseOpening = { [weak self] current in await self?.chooseOpening(current: current) }
        // A nonactivating panel can take typing without making NotchMan the active app, so the app you were
        // in stays active and gets the keyboard back as soon as the notch closes. Hovering makes it key, as do a
        // click inside (AppKit) and the hotkey; either way the model hears about it here.
        model.onWantsKeyboard = { [weak panel] in
            guard let panel, !panel.isKeyWindow else { return }
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model, model.state == .expanded, !model.tookKeyboard else { return }
                model.keyboardTaken()
                NotchFocus.notchTookKeyboard()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model, model.state == .expanded else { return }
                model.keyboardLost()
            }
        })
        // Closing the notch at any point stops the reply being read out (and talking, if you were).
        model.onClosed = { [weak self] in self?.voiceNotchClosed() }
        // A spoken answer stays on screen; a click elsewhere only stops it talking.
        model.voiceHasResult = { [weak self] in self?.voice.hasResult ?? false }
        model.opensOnVoice = { [weak self] in self?.voice.showsOnReopen ?? false }
        model.onVoiceClickedOutside = { [weak self] in self?.quietVoice() }
        model.voiceIsTalking = { [weak self] in
            guard let self else { return false }
            let listening = (self.voice.phase == .listening || self.voice.phase == .transcribing) && !self.voice.question.isEmpty
            return Speaker.shared.isSpeaking || listening
        }
        model.onCollapse = { [weak panel] in
            guard let panel, panel.isKeyWindow else { return }
            panel.makeFirstResponder(nil)
            panel.resignKey()
            if !NSApp.isActive {
                // The panel took typing without activating NotchMan; the app you were in is still active.
                NSWorkspace.shared.frontmostApplication?.activate()
            }
            NotchFocus.restore()
        }
        layout(notch)
        panel.orderFrontRegardless()
        return notch
    }

    /// Copies the app shown and the pin from `changed` to every other display's notch.
    private func syncNotches(from changed: NotchViewModel) {
        Self.sync(notches.values.map(\.model), from: changed)
    }

    /// `opened` just opened: every other notch closes, so two can never be used at once.
    private func closeNotches(except opened: NotchViewModel) {
        for notch in notches.values where Self.close(notch.model, for: opened) {
            notch.panel.ignoresMouseEvents = true
        }
    }

    static func sync(_ models: [NotchViewModel], from changed: NotchViewModel) {
        for model in models where model !== changed {
            model.adopt(selectedAppID: changed.selectedAppID, isPinned: changed.isPinned)
        }
    }

    /// Closes `model` if it's open and isn't `opened`; whether it did.
    @discardableResult
    static func close(_ model: NotchViewModel, for opened: NotchViewModel) -> Bool {
        guard model !== opened, model.state == .expanded else { return false }
        model.collapse()
        return true
    }

    /// Pins the (fixed-size, mostly transparent) panel to the top of its screen, centered on the notch.
    private func layout(_ notch: ScreenNotch) {
        notch.panel.setFrame(notch.model.geometry.rect(hanging: notch.model.windowSize), display: true)
    }

    /// Briefly shows `transient` on the notch the cursor is on (system HUDs, finished downloads, …).
    func showTransient(_ transient: NotchTransient) {
        cursorNotch?.show(transient)
    }

    /// Switches the notch to `appID` first so its view is on screen (unless `reveal` is off), then hands it the
    /// message.
    private func deliver(_ message: NotchMessage, to appID: String, reveal: Bool = true) {
        guard let app = apps.first(where: { $0.id == appID }) else { return }
        if reveal, let model = attentionTarget {
            model.select(appID)
            // An app showing something (a ChatGPT conversation a spoken request opened) takes over the voice panel.
            model.isVoiceShown = false
            if model.state == .collapsed { model.expand() }
        }
        app.receive(message)
    }

    /// Attention goes to the open notch if there is one (so it never opens a second), else the notch on the
    /// display the cursor is on.
    private var attentionTarget: NotchViewModel? {
        notches.values.map(\.model).first { $0.state == .expanded } ?? cursorNotch
    }

    /// The notch on the display the cursor is on, else the hardware notch.
    private var cursorNotch: NotchViewModel? {
        let point = NSEvent.mouseLocation
        let models = notches.values.map(\.model)
        return models.first { $0.geometry.screenFrame.insetBy(dx: 0, dy: -1).contains(point) }
            ?? models.first { $0.geometry.hasNotch }
            ?? models.first
    }

    /// A click went to another app at `point`. Every visible notch window under it gets fixed: one we track takes
    /// clicks again (it's open there); one we don't track is a leftover from an earlier display setup — it keeps
    /// drawing the apps but nothing routes clicks to it — so it's closed. Logged in full either way.
    private func repairPassthrough(at point: CGPoint) {
        let tracked = Dictionary(uniqueKeysWithValues: notches.map { (ObjectIdentifier($0.value.panel), $0) })
        let panels = NSApp.windows.compactMap { $0 as? NotchPanel }.filter(\.isVisible)
        let under = panels.filter { $0.frame.contains(point) }
        guard !under.isEmpty || notches.values.contains(where: { $0.model.state == .expanded }) else { return }
        let described = panels.map { panel -> String in
            if let (id, notch) = tracked[ObjectIdentifier(panel)] {
                return "#\(panel.windowNumber) display=\(id) \(notch.model.state) frame=\(panel.frame) hit=\(notch.model.hitRect) ignores=\(panel.ignoresMouseEvents)"
            }
            return "#\(panel.windowNumber) UNTRACKED frame=\(panel.frame) ignores=\(panel.ignoresMouseEvents)"
        }
        Self.log.error("Click went to another app at \(point.debugDescription, privacy: .public); notch windows: \(described.joined(separator: " | "), privacy: .public)")
        for panel in under {
            if let (_, notch) = tracked[ObjectIdentifier(panel)] {
                if notch.model.state == .expanded, notch.model.contains(point, slack: 4) || notch.model.holdsClicks {
                    panel.ignoresMouseEvents = false
                }
            } else {
                Self.log.error("Closing a notch window left over from an earlier display setup (#\(panel.windowNumber, privacy: .public))")
                panel.orderOut(nil)
                panel.close()
            }
        }
    }

    private func installMouseMonitors() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            // Global events go to other apps, i.e. happen outside the notch.
            let isClick = event.type == .leftMouseDown
            MainActor.assumeIsolated {
                self?.handleMouse()
                guard isClick else { return }
                self?.watchFileDragsWhileMouseDown()
                let point = NSEvent.mouseLocation
                // Clicking macOS's password AutoFill / unlock prompt: give it the keyboard, keep the notch open.
                if self?.notches.values.contains(where: { $0.model.state == .expanded }) == true,
                   NotchFocus.handOffToSystemHelper(at: point) {
                    // The notch panel takes typing even while NotchMan isn't active, so it must give up the
                    // keyboard explicitly or keystrokes keep landing in the page behind the helper.
                    self?.notches.values.forEach { notch in
                        if notch.panel.isKeyWindow {
                            notch.panel.makeFirstResponder(nil)
                            notch.panel.resignKey()
                        }
                    }
                    return
                }
                // A click another app got: if it landed on a notch window — one of ours that wasn't taking clicks, or one
                // we've lost track of (left over from a display change, still drawing but no longer handled) — log
                // every notch window, and put it right.
                self?.repairPassthrough(at: point)
                self?.notches.values.forEach { $0.model.clickedOutside(at: point) }
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            let isClick = event.type == .leftMouseDown
            let clickedNotch = isClick && event.window is NotchPanel
            // A click in the open notch while its window isn't key: make it key before the click is delivered. Inside
            // the notch, scroll views and text fields don't take a "first click" in a window that isn't key, so
            // otherwise every click on a session's rows or message box was spent just on that, and did nothing.
            if clickedNotch, let panel = event.window as? NotchPanel, !panel.isKeyWindow {
                MainActor.assumeIsolated {
                    if self?.notches.values.contains(where: { $0.panel === panel && $0.model.state == .expanded }) == true {
                        panel.makeKey()
                    }
                }
            }
            if isClick {
                let window = event.window.map { String(describing: type(of: $0)) } ?? "none"
                // Which view the click lands on, innermost first, and who has the keyboard: a click the notch gets
                // but nothing answers is something on top swallowing it.
                var chain: [String] = []
                var view = event.window?.contentView?.hitTest(event.locationInWindow)
                while let current = view, chain.count < 6 {
                    chain.append(String(describing: type(of: current)).prefix(60).description)
                    view = current.superview
                }
                let responder = event.window?.firstResponder.map { String(describing: type(of: $0)).prefix(60).description } ?? "none"
                let modal = NSApp.modalWindow.map { String(describing: type(of: $0)) } ?? "none"
                Self.log.notice("Click in NotchMan: window=\(window, privacy: .public) hit=\(chain.joined(separator: " < "), privacy: .public) responder=\(responder, privacy: .public) modal=\(modal, privacy: .public) key=\(event.window?.isKeyWindow ?? false, privacy: .public)")
            }
            MainActor.assumeIsolated {
                // A click on the empty part of a notch window that's holding clicks (see `holdsClicks`): outside.
                if clickedNotch, let notch = self?.notches.values.first(where: { $0.panel === event.window }),
                   notch.model.holdsClicks, !notch.model.contains(NSEvent.mouseLocation, slack: 4) {
                    notch.model.clickedOutside(at: NSEvent.mouseLocation)
                }
                self?.handleMouse()
                if isClick { self?.watchFileDragsWhileMouseDown() }
                // Clicking back into the notch closes macOS's password AutoFill, like clicking back into an app.
                if clickedNotch { NotchFocus.dismissSystemHelpers() }
            }
            return event
        }) {
            monitors.append(local)
        }
        // Shared text shortcuts (⇧↩ = new line in multi-line fields) for every NotchMan window, then the notch's
        // own keys (⌘1–9, Esc, list navigation).
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated {
                // Typing in the notch (a field, a list, a terminal) holds it open until Esc or a click outside.
                if let panel = event.window as? NotchPanel {
                    self?.notches.values.first { $0.panel === panel }?.model.userTyped()
                }
                return TextShortcuts.handle(event) || self?.handleKey(event) == true
            }
            return handled ? nil : event
        }) {
            monitors.append(keys)
        }
    }

    // MARK: - File drags

    /// Files dragged from anywhere (Finder, a browser, Mail) toward the notch open the app that takes them.
    /// Polls lightly while the button is down (other apps' drags don't reliably reach event monitors): a mouse-down
    /// starts it and it stops once the button is up, so an idle Mac isn't woken ten times a second.
    private func watchFileDragsWhileMouseDown() {
        guard dragTimer == nil, apps.contains(where: \.acceptsFileDrags) else { return }
        checkFileDrag()  // notes what's on the drag pasteboard before this press
        dragTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFileDrag() }
        }
    }

    private func checkFileDrag() {
        let down = NSEvent.pressedMouseButtons & 1 != 0
        let pasteboard = NSPasteboard(name: .drag)
        defer { mouseWasDown = down }
        if down && !mouseWasDown { dragChangeCount = pasteboard.changeCount }
        if !down {
            // Drag over: release the hold; the usual hover rules close the notch once the mouse leaves.
            if mouseWasDown { notches.values.forEach { $0.model.dragHeld = false } }
            dragTimer?.invalidate()
            dragTimer = nil
            return
        }
        guard pasteboard.changeCount != dragChangeCount,
              pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
              let target = apps.first(where: \.acceptsFileDrags) else { return }
        let point = NSEvent.mouseLocation
        for notch in notches.values where !notch.model.dragHeld {
            // Generous target: the notch plus a band below it.
            guard notch.model.contains(point, slack: 40) else { continue }
            notch.model.dragHeld = true
            notch.model.select(target.id)
            notch.model.expand()
            notch.panel.ignoresMouseEvents = false
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            target.fileDragEntered(urls ?? [])
        }
    }

    // MARK: - Keyboard

    /// The global hotkey opens the notch on the cursor's screen with the keyboard, or closes it again.
    /// The hotkey is the command bar's, like Spotlight: it opens the notch with the bar (or adds the bar to a notch
    /// you hovered open), and pressed again closes the bar — and the notch too, if the hotkey opened it.
    private func toggleFromHotKey() {
        guard let model = attentionTarget, let notch = notches.values.first(where: { $0.model === model }) else { return }
        switch Self.hotKeyAction(state: model.state, barShown: model.isCommandBarShown || model.isVoiceShown) {
        case .close:
            closeCommandBar(on: model)
        case .addBar, .open:
            showCommandBar(on: notch)
        }
    }

    /// Opens the notch with the bar and the keyboard (or adds the bar to a notch you hovered open).
    private func showCommandBar(on notch: ScreenNotch) {
        let model = notch.model
        if model.state == .collapsed {
            model.expand()
            model.barOpenedNotch = true
            NotchFocus.activateForTyping()
            notch.panel.makeKey()
            notch.panel.makeFirstResponder(notch.panel.contentView)
        } else {
            notch.panel.makeKey()
        }
        openCommandBar(on: model)
    }

    // MARK: - Talking

    /// The shortcut went down or up. With voice off it acts on the press, as it always has; with voice on, a tap
    /// toggles the bar on release and a hold talks.
    private func hotKeyEvent(pressed: Bool) {
        guard VoiceSettings.isEnabled else {
            if pressed { toggleFromHotKey() }
            return
        }
        if pressed {
            guard hold.press() else { return }
            Speaker.shared.stop()
            holdTimer?.cancel()
            holdTimer = Task { [weak self, threshold = hold.threshold] in
                try? await Task.sleep(for: threshold)
                guard !Task.isCancelled, let self else { return }
                if self.hold.held() == .startTalking { self.startTalking() }
            }
            return
        }
        holdTimer?.cancel()
        switch hold.release() {
        case .toggleBar: toggleFromHotKey()
        case .finishTalking: finishTalking()
        case .none, .startTalking: break
        }
    }

    /// Holding the shortcut: the notch opens small and listens, showing your words as they're transcribed.
    private func startTalking() {
        guard let model = attentionTarget else { return }
        Speaker.shared.clear()
        endWakeListening()
        talkTask?.cancel()
        voiceModel = model
        voice.startListening()
        voice.level = { [weak self] in self?.capture.level ?? 0 }
        presentVoice(.panel)
        let transcriber = Transcriber.shared
        guard transcriber.isAvailable else {
            voice.needsModel()
            Task { try? await transcriber.prepare() }
            return
        }
        Task { try? await transcriber.prepare() }  // already loaded at launch; this is cheap then
        talkTask = Task { [weak self] in
            do {
                try await self?.capture.start()
                self?.transcribeWhileTalking()
            } catch {
                self?.voice.fail(error.localizedDescription)
            }
        }
    }

    /// Re-transcribes what's been said so far a few times a second, for the live transcript.
    private func transcribeWhileTalking() {
        liveTask?.cancel()
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.voice.phase == .listening, self.capture.isRecording else { return }
                let samples = self.capture.soFar()
                guard samples.count > Int(VoiceCapture.sampleRate / 3),
                      let text = try? await Transcriber.shared.transcribe(samples),
                      !Task.isCancelled, self.voice.phase == .listening, !text.isEmpty else { continue }
                self.voice.live = text
            }
        }
    }

    private func finishTalking() {
        guard voice.phase == .listening else { return }
        liveTask?.cancel()
        voice.transcribing()
        talkTask = Task { [weak self] in
            guard let self else { return }
            let samples = await self.capture.stop(tail: 0.25)
            do {
                let heard = try await Transcriber.shared.transcribe(samples)
                guard !Task.isCancelled, self.voice.phase == .transcribing else { return }
                self.voice.live = heard
                self.handleHeard(heard)
            } catch {
                guard !Task.isCancelled else { return }
                self.voice.fail(error.localizedDescription)
            }
        }
    }

    /// Transcribed speech (from holding the shortcut, or after the wake word): snap names, then run it.
    private func handleHeard(_ heard: String) {
        guard !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            voice.cancel()
            presentVoice(.badge(NotchTransient(id: "voice", systemImage: "mic.slash", text: "Didn't catch that")))
            return
        }
        voice.handle(VocabularyFix.correct(heard, names: spokenNames()))
    }

    /// Shows a spoken request's result: a badge beside the closed notch, the voice panel, or a notch app.
    private func presentVoice(_ presentation: VoiceSession.Presentation) {
        guard let model = voiceModel ?? attentionTarget,
              let notch = notches.values.first(where: { $0.model === model }) else { return }
        switch presentation {
        case .badge(let transient):
            if model.isVoiceShown {
                // The panel is open: say it there, then close a moment later (unless something else came up).
                voice.show(result: transient.text ?? "", symbol: transient.systemImage)
                let shown = voice.reply
                Task { [weak self, weak model] in
                    try? await Task.sleep(for: .seconds(1.3))
                    guard let self, let model, model.isVoiceShown, self.voice.phase == .answered,
                          self.voice.reply == shown, self.voice.resultSymbol != nil,
                          let notch = self.notches.values.first(where: { $0.model === model }) else { return }
                    self.closeFromKeyboard(notch)
                }
            } else if model.state == .collapsed {
                model.show(transient)
            }
        case .panel:
            openVoicePanel(on: notch)
        case .reveal(let appID):
            if model.state == .collapsed { model.expand() }
            model.keyboardHeld = true
            model.isVoiceShown = false
            model.isCommandBarShown = false
            model.userSelect(appID)
        }
    }

    /// The notch opens small for listening and the reply, and stays open until you click outside it, press Esc or
    /// tap the shortcut.
    private func openVoicePanel(on notch: ScreenNotch) {
        let model = notch.model
        model.hideTransient()
        voice.cameBack()
        if model.state == .collapsed {
            model.isVoiceShown = true
            model.expand()
            model.barOpenedNotch = true
        }
        model.keyboardHeld = true
        model.isLauncherOpen = false
        model.isCommandBarShown = false
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { model.isVoiceShown = true }
        notch.panel.makeKey()
    }

    /// The notch closed. Esc and ✕ already cancelled everything; otherwise a task keeps running (it says when it's
    /// done) and an answer is kept behind the voice chip, but the voice and any listening stop.
    private func voiceNotchClosed() {
        Speaker.shared.clear()
        liveTask?.cancel()
        if voice.phase == .working {
            voice.continueInBackground()
            capture.cancel()
            hold = HoldToTalk()
            endWakeListening()
        } else if voice.hasResult {
            quietVoice()
        } else {
            cancelTalking()
        }
    }

    /// Stops it talking and listening for more, and keeps what it said on screen.
    private func quietVoice() {
        voice.mute()
        Speaker.shared.stop()
        followUpTask?.cancel()
        liveTask?.cancel()
        talkTask?.cancel()
        capture.cancel()
        hold = HoldToTalk()
        endWakeListening()
        voice.stopFollowingUp()
    }

    /// The voice panel's ✕: stop everything and put the answer away (closing the notch if it opened just for this).
    private func closeVoice(on model: NotchViewModel) {
        Speaker.shared.clear()
        cancelTalking()
        guard let notch = notches.values.first(where: { $0.model === model }) else { return }
        if model.barOpenedNotch {
            closeFromKeyboard(notch)
        } else {
            withAnimation(NotchStyle.snappy) { model.isVoiceShown = false }
            model.keyboardHeld = false
        }
    }

    /// The voice chip: back to the answer (or the task still working).
    private func showVoice(on model: NotchViewModel) {
        voiceModel = model
        voice.cameBack()
        model.isLauncherOpen = false
        model.isCommandBarShown = false
        withAnimation(NotchStyle.snappy) { model.isVoiceShown = true }
    }

    /// Opening the notch while a spoken request works out of sight (or finished there, unseen) shows its panel:
    /// what it's doing, or what it found.
    private func reopenVoiceIfNeeded(on model: NotchViewModel) {
        guard voice.showsOnReopen else { return }
        voiceModel = model
        model.hideTransient()
        voice.cameBack()
        model.isLauncherOpen = false
        model.isCommandBarShown = false
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { model.isVoiceShown = true }
    }

    /// While a request works out of sight: its current step beside the closed notch ("Reading Trello"), so you can
    /// see it's still going; a click or hover brings the whole panel back.
    private func watchBackgroundTask() {
        withObservationTracking {
            _ = voice.inBackground
            _ = voice.status
            _ = voice.phase
            _ = voice.reply
            _ = voice.question
            _ = voice.heard
            _ = voice.steps
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.fitVoicePanel()
                if let model = self.voiceModel, model.state == .collapsed {
                    if self.voice.inBackground, self.voice.phase == .working {
                        model.show(NotchTransient(id: "voice-working", systemImage: "waveform",
                                                  text: self.voice.status.isEmpty ? "Working" : self.voice.status,
                                                  tint: .accentColor, duration: 3600))
                    } else if model.transient?.id == "voice-working" {
                        model.hideTransient()
                    }
                }
                self.watchBackgroundTask()
            }
        }
    }

    /// The voice panel grows with a longer reply (about 60 characters a line at its width), up to a limit.
    private func fitVoicePanel() {
        guard let model = voiceModel else { return }
        let text: String
        switch voice.phase {
        case .answered, .working: text = voice.reply
        case .listening: text = voice.question.isEmpty ? "" : "\n\n"
        default: text = ""
        }
        func lines(_ text: String, perLine: Int) -> Int {
            text.isEmpty ? 0 : text.split(separator: "\n").reduce(0) { $0 + max(1, ($1.count + perLine - 1) / perLine) }
        }
        // What you said (all of it, small), the steps it took (up to five, or one folded line once answered), the reply.
        let heard = voice.phase == .listening ? 0 : lines(voice.heard, perLine: 82)
        let stepRows = voice.steps.isEmpty ? 0 : voice.phase == .working ? min(voice.steps.count, 5) : 1
        let height = min(NotchViewModel.maxVoiceHeight,
                         max(NotchViewModel.voiceSize.height,
                             CGFloat(lines(text, perLine: 66)) * 23 + CGFloat(heard) * 17 + CGFloat(stepRows) * 20 + 72))
        guard abs(model.voiceContentHeight - height) > 1 else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) { model.voiceContentHeight = height }
    }

    /// A task you sent out of sight that stops to ask (Allow / Deny): bring its panel back so you can answer.
    private func watchDecisionsForBackgroundTask() {
        withObservationTracking {
            _ = PendingDecisions.shared.forCommandBar
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.voice.inBackground, !PendingDecisions.shared.forCommandBar.isEmpty {
                    self.presentVoice(.panel)
                }
                self.watchDecisionsForBackgroundTask()
            }
        }
    }

    // MARK: - Wake word

    /// Listens for "Scott" when it's on (Settings → General → Voice) and the speech model is here.
    private func updateWakeListener() {
        let wanted = VoiceSettings.isEnabled && WakeWord.isEnabled && Transcriber.isDownloaded
        let listener = WakeListener.shared
        if wanted, !listener.isRunning {
            Task {
                do { try await listener.start() } catch {
                    Self.log.error("Wake word: \(error.localizedDescription, privacy: .public)")
                }
            }
        } else if !wanted, listener.isRunning {
            listener.stop()
        }
    }

    // A spoken request after "Scott" can run over several phrases (you pause, the detector splits it): it stays
    // open until you've been quiet for `utteranceGap`, and every phrase in that time is part of it.

    /// The request so far (without the wake word), while it's open.
    private var utterance = ""
    private var utteranceOpen = false
    /// The phrase now being spoken as part of it, and the one that had the wake word in it.
    private var utterancePhraseID: Int?
    private var wakePhraseID: Int?
    /// Phrases known not to be for us (their first second didn't start with the wake word).
    private var ignoredPhraseID: Int?
    /// The phrase you closed the panel on while still talking: it doesn't open it again.
    private var dismissedPhraseID: Int?
    /// Finished phrases of the request still being transcribed.
    private var piecesPending = 0
    private var wakeBusy = false
    private var wakeSkips = 0
    static let utteranceGap: Duration = .milliseconds(1000)
    /// After the wake word alone, how long it waits for you to start.
    static let wakeWait: Duration = .seconds(7)

    /// A phrase started: if a request is open and waiting, it's the next part of it.
    private func wakeStart(_ id: Int) {
        guard utteranceOpen, utterancePhraseID == nil, !hold.isDown, !capture.isRecording else { return }
        utterancePhraseID = id
        wakeArmed?.cancel()
        wakeArmed = nil
    }

    /// A phrase in progress: show it live if it's part of the request; else its first second decides whether it's
    /// for us ("Scott…", or "Scott" said over NotchMan talking).
    private func wakePartial(_ id: Int, _ samples: [Float]) {
        guard !hold.isDown, !capture.isRecording, dismissedPhraseID != id, !wakeBusy else { return }
        if utteranceOpen, utterancePhraseID != id { return }
        // Not for us so far. "Hey Scott" can still come mid-phrase, so listen to its last few seconds, once a second.
        var samples = samples
        if !utteranceOpen, ignoredPhraseID == id {
            wakeSkips += 1
            guard wakeSkips.isMultiple(of: 2) else { return }
            samples = samples.suffix(Int(VoiceCapture.sampleRate * 3))
        }
        wakeBusy = true
        Task { [weak self] in
            defer { self?.wakeBusy = false }
            guard let self, let text = try? await Transcriber.shared.transcribe(samples), !text.isEmpty else { return }
            if self.utteranceOpen {
                guard self.utterancePhraseID == id, self.voice.phase == .listening else { return }
                self.voice.live = Self.join(self.utterance, self.piece(of: text, phrase: id))
                return
            }
            // You closed it, or held the key, while this was being transcribed.
            guard self.dismissedPhraseID != id, !self.hold.isDown, !self.capture.isRecording else { return }
            if let request = Speaker.shared.isSpeaking ? WakeWord.request(in: text) : WakeWord.strip(text) {
                self.openUtterance(phrase: id)
                self.voice.live = request
            } else if samples.count > Int(VoiceCapture.sampleRate * 1.2) {
                self.ignoredPhraseID = id
            }
        }
    }

    /// A finished phrase: the next part of an open request, or "Scott, …" said in one go. One cut because it ran
    /// long (`continues`) hands straight on to the next phrase, which is part of the request too: you're still
    /// talking, so the request mustn't end in the gap.
    private func wakePhrase(_ id: Int, _ samples: [Float], continues: Bool = false) {
        guard !hold.isDown, !capture.isRecording else { return }
        let partOfRequest = utteranceOpen && utterancePhraseID == id
        if utteranceOpen, !partOfRequest { return }
        if partOfRequest {
            utterancePhraseID = continues ? id + 1 : nil
            piecesPending += 1
        }
        Task { [weak self] in
            guard let self else { return }
            let text = (try? await Transcriber.shared.transcribe(samples)) ?? ""
            if partOfRequest {
                self.piecesPending -= 1
                guard self.utteranceOpen else { return }
                let piece = self.piece(of: text, phrase: id)
                // Its own words, picked up by the mic: not you.
                if self.followUpListening, Self.isEcho(piece, of: self.voice.question) {
                    self.voice.live = self.utterance
                    return self.waitForMore()
                }
                self.utterance = Self.join(self.utterance, piece)
                self.voice.live = self.utterance
                Self.log.notice("Wake: phrase \(id) added; request is \(self.utterance.count) characters")
                self.waitForMore()
                return
            }
            guard !text.isEmpty, self.dismissedPhraseID != id,
                  let request = Speaker.shared.isSpeaking ? WakeWord.request(in: text) : WakeWord.strip(text) else { return }
            self.openUtterance(phrase: nil)
            self.utterance = request
            self.voice.live = request
            if continues { self.utterancePhraseID = id + 1 }
            self.waitForMore()
        }
    }

    /// The words of a phrase that belong to the request: after the wake word, in the phrase that had it.
    private func piece(of text: String, phrase id: Int) -> String {
        id == wakePhraseID ? (WakeWord.request(in: text) ?? text) : text
    }

    /// Mostly words of what it just said (three words or more): the mic hearing its own voice.
    static func isEcho(_ heard: String, of said: String) -> Bool {
        let words = { (text: String) in VoiceRouting.normalized(text).split(separator: " ").map(String.init) }
        let heardWords = words(heard)
        guard heardWords.count >= 3 else { return false }
        let saidWords = Set(words(said))
        let overlap = heardWords.filter(saidWords.contains).count
        return Double(overlap) / Double(heardWords.count) >= 0.7
    }

    static func join(_ a: String, _ b: String) -> String {
        [a, b].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Listening for the answer to a question it asked.
    private var followUpListening = false
    /// The always-on listener was started just for that (Listen for "Scott" is off).
    private var startedForFollowUp = false
    private var followUpTask: Task<Void, Never>?

    /// A reply asked you something: once it's done saying it, listen (no wake word, no key) for your answer.
    private func listenForFollowUp() {
        followUpTask?.cancel()
        followUpTask = Task { [weak self] in
            // Not until it's finished saying all of it, and a beat after (so the room's echo of its last words
            // isn't taken for you).
            for _ in 0..<1200 where Speaker.shared.isSpeaking {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Speaker.shared.isSpeaking else { return }
            guard let self, !Task.isCancelled, let followUp = self.voice.followUp, !self.hold.isDown,
                  !self.capture.isRecording, !self.utteranceOpen else { return }
            // Only while you can see it: its panel is open (or, for a chat's question, the chat).
            if case .chat = followUp {} else if self.voiceModel?.isVoiceShown != true { return }
            let listener = WakeListener.shared
            if !listener.isRunning {
                do { try await listener.start() } catch { return }
                self.startedForFollowUp = true
            }
            guard self.voice.followUp != nil else { return }
            self.voiceModel = self.voiceModel ?? self.attentionTarget
            self.voice.listenForFollowUp()
            self.voice.level = { listener.level }
            self.presentVoice(.panel)
            self.utteranceOpen = true
            self.utterance = ""
            self.utterancePhraseID = nil
            self.wakePhraseID = nil
            self.followUpListening = true
            self.waitForMore()
        }
    }

    /// "Scott" heard: quiet, open the notch listening, and start a request.
    private func openUtterance(phrase id: Int?) {
        Self.log.notice("Wake: heard the wake word (phrase \(id.map(String.init) ?? "final", privacy: .public))")
        Speaker.shared.clear()
        guard let model = attentionTarget else { return }
        utteranceOpen = true
        utterance = ""
        utterancePhraseID = id
        wakePhraseID = id
        voiceModel = model
        voice.startListening()
        voice.level = { WakeListener.shared.level }
        presentVoice(.panel)
    }

    /// Between phrases: wait a moment for you to go on; quiet that long ends the request (much longer if you've
    /// only said the wake word).
    private func waitForMore() {
        guard utteranceOpen, utterancePhraseID == nil, piecesPending == 0 else { return }
        wakeArmed?.cancel()
        let wait = utterance.isEmpty ? Self.wakeWait : Self.utteranceGap
        wakeArmed = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, self.utteranceOpen, self.utterancePhraseID == nil else { return }
            self.finishUtterance()
        }
    }

    private func finishUtterance() {
        let request = utterance
        Self.log.notice("Wake: request done, \(request.count) characters")
        let answering = followUpListening
        endWakeListening()
        if answering {
            // An answer to the question it asked (nothing said: keep showing the question).
            if request.isEmpty { return voice.stopWaitingForFollowUp() }
            voice.live = request
            return voice.answerFollowUp(VocabularyFix.correct(request, names: spokenNames()))
        }
        if request.isEmpty || WakeWord.isStop(request) { return stopVoice() }
        voice.live = request
        handleHeard(request)
    }

    private func endWakeListening() {
        followUpListening = false
        if startedForFollowUp {
            // It was only on for the follow-up.
            startedForFollowUp = false
            if !WakeWord.isEnabled { WakeListener.shared.stop() }
        }
        wakeArmed?.cancel()
        wakeArmed = nil
        utteranceOpen = false
        utterance = ""
        utterancePhraseID = nil
        wakePhraseID = nil
        piecesPending = 0
    }

    /// "Scott, stop": quiet, and close the panel if it's showing.
    private func stopVoice() {
        Speaker.shared.clear()
        cancelTalking()
        if let model = voiceModel, model.isVoiceShown, let notch = notches.values.first(where: { $0.model === model }) {
            closeFromKeyboard(notch)
        }
    }

    /// Stops listening and whatever the spoken request was doing (Esc).
    private func cancelTalking() {
        if utteranceOpen, let id = utterancePhraseID { dismissedPhraseID = id }
        followUpTask?.cancel()
        endWakeListening()
        liveTask?.cancel()
        talkTask?.cancel()
        capture.cancel()
        hold = HoldToTalk()
        voice.cancel()
    }

    /// Names a misheard word is snapped to: projects, sessions, apps, shelf folders.
    private func spokenNames() -> [String] {
        let offered = commands(for: "")
        var names = offered.items.map(\.title)
        names += offered.items.compactMap { $0.subtitle?.components(separatedBy: " · ").first }
        names += ["ChatGPT", "NotchMan", "Claude", "Claude Code"] + VoiceRouting.chatGPTTopics + InstalledApps.shared.apps.map(\.name)
        return Array(Set(names.filter { !$0.contains(" ") || $0.count <= 24 }))
    }

    enum HotKeyAction: Equatable {
        /// Open the notch with the bar.
        case open
        /// The notch is open (hovered): show the bar in it.
        case addBar
        /// Close the bar (and the notch, if the hotkey opened it).
        case close
    }

    static func hotKeyAction(state: NotchViewModel.State, barShown: Bool) -> HotKeyAction {
        if state == .collapsed { return .open }
        return barShown ? .close : .addBar
    }

    // MARK: - Opening to what's relevant

    /// The app a hover opening should show instead of `current`, if any (see `OpeningChooser`).
    func chooseOpening(current: String) async -> String? {
        guard UserDefaults.standard.object(forKey: OpeningChooser.enabledKey) as? Bool ?? true else { return nil }
        let states = apps.map { OpeningChooser.AppState(id: $0.id, name: $0.name, relevance: $0.relevance) }
        return OpeningChooser.pick(apps: states, current: current)
    }

    // MARK: - Command bar

    func openCommandBar(on model: NotchViewModel) {
        commandBar.reset()
        // Typing in it keeps the notch open until Esc or a click outside, wherever the mouse goes.
        model.keyboardHeld = true
        model.isLauncherOpen = false
        model.isVoiceShown = false
        withAnimation(.easeOut(duration: 0.12)) { model.isCommandBarShown = true }
    }

    /// Esc in an empty bar: back to the app underneath, with the keyboard.
    /// Esc in an empty bar, or the hotkey again: if the hotkey opened the notch just for the bar, close the notch;
    /// else go back to the app underneath, with the keyboard.
    func closeCommandBar(on model: NotchViewModel) {
        guard let notch = notches.values.first(where: { $0.model === model }) else { return }
        if model.barOpenedNotch {
            closeFromKeyboard(notch)
            return
        }
        withAnimation(.easeOut(duration: 0.12)) {
            model.isCommandBarShown = false
            model.isVoiceShown = false
        }
        // Back to an ordinary hover: moving away closes the notch again.
        model.keyboardHeld = false
        notch.panel.makeFirstResponder(notch.panel.contentView)
    }

    /// Everything the apps offer for `query`, plus each app itself (to switch to it).
    func commands(for query: String) -> NotchCommands {
        var all = Self.macAppCommands(query)
        for provider in commandProviders {
            let offered = provider(query)
            all.items += offered.items
            all.actions += offered.actions
            all.fallbacks += offered.fallbacks
        }
        for app in apps {
            let offered = app.commands(for: query)
            all.items += offered.items
            all.actions += offered.actions
            all.fallbacks += offered.fallbacks
            all.items.append(CommandItem(id: "app." + app.id, title: app.name, symbol: app.iconSystemName, kind: "App",
                                         revealsApp: app.id, run: {}))
        }
        return all
    }

    /// A command ran: show the app it belongs to, or close the notch (it opened something elsewhere).
    private func commandRan(revealing appID: String?) {
        guard let notch = notches.values.first(where: { $0.model.isCommandBarShown }) else { return }
        if let appID {
            notch.model.userSelect(appID)
            notch.panel.makeFirstResponder(notch.panel.contentView)
        } else {
            closeFromKeyboard(notch)
        }
    }

    private func closeFromKeyboard(_ notch: ScreenNotch) {
        notch.model.collapse()
        notch.panel.makeFirstResponder(nil)
        notch.panel.resignKey()
        NotchFocus.restore()
    }

    /// ⌘1–9 switch apps; Esc closes All Apps, then the notch; anything else goes to the selected app unless something is being typed.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard let panel = event.window as? NotchPanel,
              let notch = notches.values.first(where: { $0.panel === panel }),
              notch.model.state == .expanded else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) {
            guard digit <= apps.count else { return true }
            // Switching by keyboard: keep the notch open until Esc or a click outside, wherever the mouse is.
            notch.model.keyboardHeld = true
            notch.model.userSelect(apps[digit - 1].id)
            return true
        }
        guard !Self.isTyping(panel.firstResponder) else { return false }
        if event.keyCode == 53, notch.model.isLauncherOpen {  // Esc closes All Apps before the notch
            notch.model.toggleLauncher()
            return true
        }
        if event.keyCode == 53 {  // Esc: the app may use it first (e.g. to drop a selection)
            // Esc cancels a spoken request outright (a click outside lets a running one finish out of sight).
            if notch.model.isVoiceShown { cancelTalking(); closeFromKeyboard(notch); return true }
            if notch.model.selectedApp?.handleKey(event) != true { closeFromKeyboard(notch) }
            return true
        }
        return notch.model.selectedApp?.handleKey(event) ?? false
    }

    /// Text fields, terminals and web pages want every key themselves.
    static func isTyping(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder is NSTextView { return true }
        var view = responder as? NSView
        while let current = view {
            if current is NotchTypingView || current is WKWebView { return true }
            view = current.superview
        }
        return false
    }

    private func handleMouse() {
        let point = NSEvent.mouseLocation
        // Over one of NotchMan's own pop-ups (password AutoFill, a menu, a file picker or alert opened from the notch):
        // treat it as still being in the notch so it doesn't close underneath.
        let overOwnPopup = NSApp.windows.contains { window in
            window.isVisible && !(window is NotchPanel) && (!window.styleMask.contains(.titled) || Self.isDialog(window))
                && window.frame.contains(point)
        }
        for notch in notches.values {
            if !overOwnPopup { notch.model.mouseMoved(to: point) }
            // Only capture clicks inside the visible notch shape; pass everything else through.
            // While files are dragged to it, the notch keeps taking the drag (a mouse update mid-drag must not let
            // the drop fall through to the app behind).
            notch.panel.ignoresMouseEvents = !(notch.model.dragHeld || notch.model.contains(point)
                || (notch.model.holdsClicks && notch.panel.frame.contains(point)))
            // A text field in the notch makes the panel key; once collapsed, hand the keyboard back
            // to the app the user was in so keystrokes don't go to the hidden panel.
            if notch.model.state == .collapsed, notch.panel.isKeyWindow, !NSApp.isActive {
                notch.panel.resignKey()
                NSWorkspace.shared.frontmostApplication?.activate()
            }
        }
        // Typing in a web page activated NotchMan; once every notch has closed, give focus back.
        if notches.values.allSatisfy({ $0.model.state == .collapsed }) {
            NotchFocus.restore()
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
