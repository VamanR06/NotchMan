import SwiftUI
import NotchKit

@MainActor @Observable
final class NotchViewModel {
    enum State { case collapsed, expanded }

    private(set) var state: State = .collapsed
    var selectedAppID: String {
        didSet {
            guard selectedAppID != oldValue else { return }
            noteUsed(selectedAppID)
            onSharedChange?(self)
        }
    }
    /// The app shown or the pin changed: the engine copies it to the notches on other displays, so every notch
    /// shows the same thing.
    @ObservationIgnored var onSharedChange: ((NotchViewModel) -> Void)?
    /// It just opened: the engine closes the others.
    @ObservationIgnored var onExpand: ((NotchViewModel) -> Void)?
    private(set) var pulsing = false
    /// The pointer is resting on the closed notch (it's about to open): the notch swells slightly, so you can
    /// see it noticed you.
    private(set) var isHovering = false
    var geometry: NotchGeometry

    /// The dock's apps; changes when a generated app is added or removed.
    var apps: [any NotchApp] {
        didSet {
            if !apps.contains(where: { $0.id == selectedAppID }) { selectedAppID = apps.first?.id ?? "" }
        }
    }

    /// The All Apps grid is showing over the selected app.
    var isLauncherOpen = false
    /// The command bar is showing over the selected app.
    var isCommandBarShown = false
    /// The voice panel (what you said, and the reply) is showing over the app.
    var isVoiceShown = false
    /// It's closing (or closed) from the voice panel, so that stays what fades out. Switching to the app underneath on
    /// the way out would build and lay it out just to throw it away; with a live terminal in it that froze the notch,
    /// still on screen, for seconds.
    private var closedOnVoice = false
    /// The open notch's content is the voice panel, rather than an app.
    var showsVoicePanel: Bool { isVoiceShown || closedOnVoice }
    /// The hotkey opened the notch for the bar, so closing the bar closes the notch too.
    @ObservationIgnored var barOpenedNotch = false

    /// While pinned, the expanded notch stays open when the mouse leaves.
    var isPinned = false {
        didSet { if isPinned != oldValue { onSharedChange?(self) } }
    }
    /// A menu (context menu, ✨, …) is open; the mouse is on it, outside the notch, so don't collapse.
    @ObservationIgnored var isMenuOpen = false
    /// Apps asking to stay open while selected (`NotchContext.holdOpen`).
    @ObservationIgnored var heldApps: Set<String> = []

    /// Opened because files are being dragged to it: stays open until the drag ends.
    @ObservationIgnored var dragHeld = false

    /// Opened with the global hotkey: stays open (on any app) until Esc, the hotkey again, or a click outside.
    @ObservationIgnored var keyboardHeld = false

    private var isHeld: Bool { keyboardHeld || dragHeld || heldApps.contains(selectedAppID) }

    /// The user is pointing at the notch, so it takes the keyboard (to type in it, ⌘1–9, arrows, Esc) while the app
    /// they were in stays active. Never for openings they didn't ask for (a meeting heads-up).
    @ObservationIgnored var onWantsKeyboard: (() -> Void)?
    /// The notch closed after it had the keyboard; give it back.
    @ObservationIgnored var onCollapse: (() -> Void)?
    /// The notch closed, however it closed (stops a reply being read out).
    @ObservationIgnored var onClosed: (() -> Void)?
    /// The notch has the keyboard this opening (hovering, a click inside or the hotkey); the engine reports it through
    /// `keyboardTaken()` when the window becomes key.
    @ObservationIgnored private(set) var tookKeyboard = false
    /// After switching apps the shape can shrink out from under the cursor. While the cursor is still where
    /// the previous (larger) shape was, that doesn't count as leaving.
    @ObservationIgnored private var selectionGraceRect: CGRect?

    // Layout constants.
    /// Collapsed layout: width of one chip slot, of each side of a split (media) activity, and the margin
    /// kept clear of the shape's outer edge so content doesn't crowd the rounded corners.
    let chipSlotWidth: CGFloat = 66
    let splitSideWidth: CGFloat = 40
    let activityEdgeInset: CGFloat = 12
    /// Gap between neighbouring items on one side, so separate activities don't run together.
    let activitySpacing: CGFloat = 12
    /// At most this many activities show at once.
    let maxActivities = 3
    let expandedBottomPadding: CGFloat = 14

    /// A short-lived status (HUD) shown in place of the chips while collapsed.
    private(set) var transient: NotchTransient?
    @ObservationIgnored private var transientExpiry: Task<Void, Never>?
    /// Width of each side of the collapsed notch while a transient shows.
    let transientSideWidth: CGFloat = 72

    @ObservationIgnored private var pendingCollapse: Task<Void, Never>?
    @ObservationIgnored private var pendingExpand: Task<Void, Never>?
    /// Picks the app a hover opening should show (given the one shown last), or nil to stay. Set by the engine.
    @ObservationIgnored var chooseOpening: ((String) async -> String?)?
    @ObservationIgnored private var openingChoice: Task<Void, Never>?
    /// The chosen app, waiting for the notch to finish opening.
    @ObservationIgnored private var chosenApp: String?
    /// When this opening started showing, and what it showed: a late or overruled choice is dropped.
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var shownAtOpening: String?
    /// How long after opening a choice may still switch the app (later it would pull the rug).
    static let choiceWindow: TimeInterval = 1.5
    /// Set while an app-requested expansion is showing; cleared once the user hovers.
    @ObservationIgnored private var attentionExpansion = false

    init(apps: [any NotchApp], geometry: NotchGeometry) {
        self.apps = apps
        self.geometry = geometry
        self.selectedAppID = apps.first?.id ?? ""
    }

    var selectedApp: (any NotchApp)? {
        apps.first { $0.id == selectedAppID } ?? apps.first
    }

    /// An app's activity, keyed by the app so chip widths can be remembered.
    struct ActivityEntry {
        let id: String
        let activity: NotchActivity
        var priority: Int { activity.priority }
    }

    /// All published activities, highest priority first.
    private var activities: [ActivityEntry] {
        apps.compactMap { app in app.activity.map { ActivityEntry(id: app.id, activity: $0) } }
            .sorted { $0.priority > $1.priority }
    }

    /// Measured chip widths (chips size to their content); `chipSlotWidth` until measured.
    var chipWidths: [String: CGFloat] = [:]

    func chipWidth(_ id: String) -> CGFloat {
        min(chipWidths[id] ?? chipSlotWidth, maxChipWidth)
    }

    let maxChipWidth: CGFloat = 96

    /// What goes where beside the collapsed notch.
    struct CollapsedLayout {
        /// A split (media) activity on top: its leading/trailing hug the notch.
        var split: ActivityEntry?
        /// Chips on each side, nearest the notch first.
        var left: [ActivityEntry] = []
        var right: [ActivityEntry] = []
        var leftWidth: CGFloat = 0
        var rightWidth: CGFloat = 0
        var isEmpty: Bool { split == nil && left.isEmpty && right.isEmpty }
    }

    /// The top activity takes the split layout if it has one; the rest are chips filling the right side
    /// first, then the left, so a single chip extends the notch on one side only.
    var collapsedLayout: CollapsedLayout {
        var layout = CollapsedLayout()
        var rest = Array(activities.prefix(maxActivities))
        if let first = rest.first, first.activity.isSplit {
            layout.split = first
            rest.removeFirst()
        }
        for (index, activity) in rest.enumerated() {
            if index.isMultiple(of: 2) { layout.right.append(activity) } else { layout.left.append(activity) }
        }
        let split = layout.split != nil
        func width(_ chips: [ActivityEntry]) -> CGFloat {
            let items = chips.count + (split ? 1 : 0)
            guard items > 0 else { return 0 }
            return (split ? splitSideWidth : 0) + chips.map { chipWidth($0.id) }.reduce(0, +)
                + CGFloat(items - 1) * activitySpacing + activityEdgeInset
        }
        layout.leftWidth = width(layout.left)
        layout.rightWidth = width(layout.right)
        return layout
    }

    // MARK: - Dock

    /// The dock's icons (and the All Apps button) are this wide, this far apart.
    let dockItemWidth: CGFloat = 28
    let dockSpacing: CGFloat = 4
    /// Space between the expanded shape's edge and its content.
    var expandedSideInset: CGFloat { topCornerRadius + 16 }

    /// Room on each side of the physical notch in the expanded top row.
    var expandedWingWidth: CGFloat {
        max(0, (expandedSize.width - geometry.notchSize.width) / 2 - expandedSideInset)
    }

    /// How many recently used apps the dock shows between the first app (Today) and All Apps. The same for every
    /// app, however wide its notch.
    static let dockRecentCount = 3
    static let recentAppsKey = "dockRecentApps"

    /// App ids by when you last used them, newest first (like ⌘Tab). Kept across launches.
    private(set) var recentAppIDs: [String] = UserDefaults.standard.stringArray(forKey: NotchViewModel.recentAppsKey) ?? []
    /// The recents the dock shows while open: fixed when the notch opens, so icons don't move under the pointer.
    private var frozenRecents: [String]?

    /// Taking on another display's app isn't you using it, and that display already saved it. Saving here would also
    /// change settings while the engine is still making this notch.
    @ObservationIgnored private var isAdopting = false

    private func noteUsed(_ appID: String) {
        recentAppIDs.removeAll { $0 == appID }
        recentAppIDs.insert(appID, at: 0)
        if recentAppIDs.count > 20 { recentAppIDs.removeLast(recentAppIDs.count - 20) }
        if !isAdopting { UserDefaults.standard.set(recentAppIDs, forKey: Self.recentAppsKey) }
    }

    /// The apps in the dock row beside the notch, and whether the rest wait behind the All Apps button.
    var dockApps: (shown: [any NotchApp], overflow: Bool) {
        let ids = Self.dockSlots(apps: apps.map(\.id), recents: frozenRecents ?? recentAppIDs,
                                 selected: selectedAppID, count: Self.dockRecentCount)
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (ids.shown.compactMap { byID[$0] }, ids.overflow)
    }

    /// The dock: the first app always, then the `count` most recently used others (then the rest in dock order,
    /// if few have been used), then All Apps. The selected app is always in view: if it isn't among them, it
    /// takes the last recent slot. When everything fits in those slots plus All Apps' place, all show in order.
    static func dockSlots(apps: [String], recents: [String], selected: String?,
                          count: Int) -> (shown: [String], overflow: Bool) {
        guard apps.count > count + 2 else { return (apps, false) }
        guard let first = apps.first else { return ([], false) }
        let others = Array(apps.dropFirst())
        let used = recents.filter { $0 != first && others.contains($0) }
        let ordered = used + others.filter { !used.contains($0) }
        var middle = Array(ordered.prefix(count))
        if let selected, selected != first, !middle.contains(selected), others.contains(selected) {
            middle[middle.count - 1] = selected
        }
        return ([first] + middle, true)
    }

    func toggleLauncher() {
        withAnimation(.easeOut(duration: 0.15)) {
            // All Apps covers the app's place, which the voice panel takes while it's up: tuck the answer away.
            if !isLauncherOpen, isVoiceShown { isVoiceShown = false }
            isLauncherOpen.toggle()
        }
    }

    var topCornerRadius: CGFloat { state == .expanded ? 14 : 6 }
    var bottomCornerRadius: CGFloat { state == .expanded ? NotchStyle.shellRadius : isHovering ? 12 : 10 }

    /// How the shape animates its next change of size: springy opening, calm closing, quick between apps.
    private(set) var shapeAnimation: Animation = NotchStyle.open
    /// False from switching apps until the shape has (nearly) reached the new app's size; the app's content is hidden
    /// meanwhile, then fades in.
    private(set) var appContentRevealed = true
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    static let switchSpring = Animation.spring(response: 0.22, dampingFraction: 1)
    /// About how long `switchSpring` takes to get (nearly) there.
    static let switchGrowDelay = 0.34
    /// About how long `NotchStyle.open` takes to get most of the way open.
    static let openContentDelay = 0.24

    /// How much the closed notch swells under the pointer.
    static let hoverSwell = CGSize(width: 14, height: 3)

    /// Size of the black notch shape (including the flared top corners).
    var shapeSize: CGSize {
        let notch = geometry.notchSize
        switch state {
        case .collapsed:
            let swell = isHovering ? Self.hoverSwell : .zero
            if transient != nil {
                return CGSize(width: notch.width + 2 * topCornerRadius + 2 * transientSideWidth + swell.width,
                              height: notch.height + swell.height)
            }
            let layout = collapsedLayout
            return CGSize(width: notch.width + 2 * topCornerRadius + layout.leftWidth + layout.rightWidth + swell.width,
                          height: notch.height + swell.height)
        case .expanded:
            return expandedSize
        }
    }

    /// Size of the shape when expanded with the selected app.
    /// The open notch while you talk to it: just big enough for what you said and the reply.
    static let voiceSize = CGSize(width: 640, height: 132)
    /// Taller for a longer reply (set by the engine; at most `maxVoiceHeight`).
    var voiceContentHeight: CGFloat = NotchViewModel.voiceSize.height
    static let maxVoiceHeight: CGFloat = 420

    var expandedSize: CGSize {
        if showsVoicePanel {
            return CGSize(width: Self.voiceSize.width,
                          height: geometry.notchSize.height + voiceContentHeight + expandedBottomPadding)
        }
        let content = selectedApp?.expandedHeight ?? 120
        let width = selectedApp?.expandedWidth ?? 620
        return CGSize(width: width, height: geometry.notchSize.height + content + expandedBottomPadding)
    }

    /// Size the window must have to contain any state (plus room for the shadow).
    var windowSize: CGSize {
        let tallest = apps.map(\.expandedHeight).max() ?? 120
        let widest = apps.map(\.expandedWidth).max() ?? 620
        return CGSize(width: widest + 60,
                      height: geometry.notchSize.height + tallest + expandedBottomPadding + 40)
    }

    /// How far the shape's center sits right of the notch's center (the collapsed sides can differ).
    var shapeOffsetX: CGFloat {
        guard state == .collapsed, transient == nil else { return 0 }
        let layout = collapsedLayout
        return (layout.rightWidth - layout.leftWidth) / 2
    }

    /// The interactive region in global screen coordinates.
    var hitRect: CGRect {
        geometry.rect(hanging: shapeSize).offsetBy(dx: shapeOffsetX, dy: 0)
    }

    /// Whether `point` is over the notch. The rect is extended above the screen's top edge: a cursor
    /// pushed against the top (as it is under the physical notch) reports y == maxY, which
    /// `CGRect.contains` treats as outside.
    func contains(_ point: CGPoint, slack: CGFloat = 0) -> Bool {
        Self.contains(cachedHitRect, point, slack: slack)
    }

    /// `hitRect` for mouse moves, which arrive from anywhere on screen many times a second: collapsed, working it out
    /// asks every app for its chip, so it's reused for a moment (expanded it's cheap and always fresh).
    private var cachedHitRect: CGRect {
        guard state == .collapsed else { return hitRect }
        let now = Date()
        if let cache = hitCache, cache.transient == (transient != nil), now.timeIntervalSince(cache.at) < 0.3 {
            return cache.rect
        }
        let rect = hitRect
        hitCache = (rect, now, transient != nil)
        return rect
    }

    @ObservationIgnored private var hitCache: (rect: CGRect, at: Date, transient: Bool)?

    static func contains(_ hitRect: CGRect, _ point: CGPoint, slack: CGFloat) -> Bool {
        var rect = hitRect.insetBy(dx: -slack, dy: -slack)
        rect.size.height += 4
        return rect.contains(point)
    }

    // MARK: - Mouse

    /// How long the pointer must rest on the notch before it opens, so brushing past doesn't open it.
    static let hoverDelayKey = "hoverDelay"
    static let defaultHoverDelay: Double = 0.35

    static var hoverDelay: Double {
        let stored = UserDefaults.standard.object(forKey: hoverDelayKey) as? Double ?? defaultHoverDelay
        return min(max(stored, 0.05), 2)
    }

    func mouseMoved(to point: CGPoint) {
        switch state {
        case .collapsed:
            // Slightly generous hover target so the notch is easy to hit.
            if contains(point, slack: 4) {
                guard pendingExpand == nil else { return }
                setHovering(true)
                apps.forEach { $0.notchWillOpen() }
                startChoosingOpening()
                pendingExpand = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.hoverDelay))
                    guard !Task.isCancelled else { return }
                    self?.pendingExpand = nil
                    self?.expand()
                    self?.takeKeyboard()
                    self?.offerOpening()
                }
            } else {
                setHovering(false)
                pendingExpand?.cancel()
                pendingExpand = nil
                openingChoice?.cancel()
                openingChoice = nil
            }
        case .expanded:
            // Same slack as the collapsed hover target, so the two states can't fight over the edge.
            if contains(point, slack: 4) {
                attentionExpansion = false
                selectionGraceRect = nil
                pendingCollapse?.cancel()
                pendingCollapse = nil
                takeKeyboard()
            } else if let grace = selectionGraceRect, Self.contains(grace, point, slack: 4) {
                // Still inside where the notch was before switching apps.
                pendingCollapse?.cancel()
                pendingCollapse = nil
            } else if !attentionExpansion, !isPinned, !isMenuOpen, !isHeld, !voiceStaysOpen, pendingCollapse == nil {
                selectionGraceRect = nil
                scheduleCollapse(after: .milliseconds(250))
            }
        }
    }

    /// A click outside the notch (seen by the global monitor) closes a held notch; pinned ones stay.
    /// You're typing in the open notch: its window keeps taking clicks even where it's empty, so a click meant
    /// for it can't fall through to the app behind while NotchMan is busy (a click on the empty part closes it).
    var holdsClicks: Bool { state == .expanded && keyboardHeld && !isPinned }

    func clickedOutside(at point: CGPoint) {
        guard state == .expanded, !isPinned, !contains(point, slack: 4) else { return }
        // A spoken answer: a click while it's talking (or listening for more) only quiets it; the next one closes the
        // notch (the answer waits behind the voice chip).
        if voiceStaysOpen {
            if voiceIsTalking() {
                keyboardHeld = false
                onVoiceClickedOutside()
            } else {
                collapse()
            }
            return
        }
        guard isHeld else { return }
        collapse()
    }

    /// The voice panel shows an answer (or a task still working): it stays open until you close it, wherever you
    /// click or move the mouse.
    var voiceStaysOpen: Bool { state == .expanded && isVoiceShown && voiceHasResult() }
    @ObservationIgnored var voiceHasResult: () -> Bool = { false }
    /// A spoken request is working out of sight (or finished unseen): opening shows it, not the app.
    @ObservationIgnored var opensOnVoice: () -> Bool = { false }
    /// Reading the answer out, or listening for a follow-up.
    @ObservationIgnored var voiceIsTalking: () -> Bool = { false }
    @ObservationIgnored var onVoiceClickedOutside: () -> Void = {}

    /// Shows the app that claims this opening, now and once a moment later (its check may still be running),
    /// unless the user has picked an app themselves by then.
    private func offerOpening() {
        openedAt = Date()
        shownAtOpening = selectedAppID
        claimOpening()
        applyChosenApp()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            // Still showing what the opening showed (or what was chosen for it): you haven't picked an app yourself.
            guard let self, self.state == .expanded, self.selectedAppID == self.shownAtOpening else { return }
            self.claimOpening()
        }
    }

    private func claimOpening() {
        if let app = apps.first(where: \.claimsNotchOnOpen), app.id != selectedAppID { select(app.id) }
    }

    /// Asks which app fits as the hover starts, so the answer is usually back by the time the notch is open.
    private func startChoosingOpening() {
        openingChoice?.cancel()
        chosenApp = nil
        guard let chooseOpening else { return }
        let shown = selectedAppID
        openingChoice = Task { [weak self] in
            let choice = await chooseOpening(shown)
            guard let self, !Task.isCancelled else { return }
            self.chosenApp = choice
            self.applyChosenApp()
        }
    }

    /// Shows the chosen app once the notch is open — unless an app claimed the opening, you've switched apps
    /// yourself, or it's been open too long for a switch to feel like part of opening.
    private func applyChosenApp(now: Date = Date()) {
        guard let choice = chosenApp, state == .expanded, let openedAt,
              now.timeIntervalSince(openedAt) <= Self.choiceWindow, selectedAppID == shownAtOpening,
              !apps.contains(where: \.claimsNotchOnOpen), choice != selectedAppID,
              apps.contains(where: { $0.id == choice }) else { return }
        chosenApp = nil
        select(choice)
        shownAtOpening = choice
    }

    private func takeKeyboard() {
        guard state == .expanded, !tookKeyboard else { return }
        onWantsKeyboard?()
    }

    /// The notch's window stopped being key while open (you clicked another app, a pop-up took it): hovering or
    /// clicking takes it back, and closing has nothing to hand back.
    func keyboardLost() {
        tookKeyboard = false
    }

    /// The notch's window became key (hovering, a click inside, or the hotkey), so closing must hand the keyboard back.
    func keyboardTaken() {
        guard state == .expanded else { return }
        tookKeyboard = true
    }

    /// A key was typed in the notch: you're using it, so moving the mouse away no longer closes it (Esc, the hotkey
    /// or a click outside does), as with the hotkey.
    func userTyped() {
        guard state == .expanded else { return }
        keyboardHeld = true
        pendingCollapse?.cancel()
        pendingCollapse = nil
    }

    func expand() {
        pendingCollapse?.cancel()
        pendingCollapse = nil
        let opening = state == .collapsed
        if opening {
            // Decided before it opens, so the app underneath isn't built only to be covered.
            if opensOnVoice() { isVoiceShown = true }
            closedOnVoice = false
            frozenRecents = recentAppIDs
            shapeAnimation = NotchStyle.open
        }
        withAnimation(NotchStyle.open) {
            isHovering = false
            state = .expanded
        }
        if opening { onExpand?(self) }
    }

    /// Takes on another notch's shared state (the app shown and the pin) without echoing it back.
    func adopt(selectedAppID: String, isPinned: Bool) {
        let handler = onSharedChange
        onSharedChange = nil
        isAdopting = true
        defer {
            onSharedChange = handler
            isAdopting = false
        }
        if apps.contains(where: { $0.id == selectedAppID }) { self.selectedAppID = selectedAppID }
        self.isPinned = isPinned
    }

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering, state == .collapsed else { return }
        withAnimation(NotchStyle.snappy) { isHovering = hovering }
    }

    func collapse() {
        shapeAnimation = NotchStyle.close
        revealTask?.cancel()
        appContentRevealed = true
        if state == .expanded { onClosed?() }
        attentionExpansion = false
        // Holds last for one opening: the next time, moving away closes the notch again until re-held.
        heldApps.removeAll()
        keyboardHeld = false
        dragHeld = false
        selectionGraceRect = nil
        isLauncherOpen = false
        isCommandBarShown = false
        if state == .expanded { closedOnVoice = isVoiceShown }
        isVoiceShown = false
        barOpenedNotch = false
        openingChoice?.cancel()
        openingChoice = nil
        chosenApp = nil
        openedAt = nil
        let hadKeyboard = tookKeyboard
        tookKeyboard = false
        withAnimation(NotchStyle.close) {
            isHovering = false
            state = .collapsed
        }
        frozenRecents = nil
        if hadKeyboard { onCollapse?() }
    }

    private func scheduleCollapse(after delay: Duration) {
        pendingCollapse?.cancel()
        pendingCollapse = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.pendingCollapse = nil
            self?.collapse()
        }
    }

    /// A switch you made (dock, ⌘-number, a command): apps hear about it, so one that claims openings can yield.
    func userSelect(_ appID: String) {
        apps.forEach { $0.userSwitched(to: appID) }
        // Off to an app: the voice answer waits behind its chip in the top row.
        if isVoiceShown { withAnimation(NotchStyle.snappy) { isVoiceShown = false } }
        select(appID)
    }

    func select(_ appID: String) {
        if state == .expanded, appID != selectedAppID {
            // Remember the larger of the old shape and any earlier grace area, so quick switches chain.
            selectionGraceRect = selectionGraceRect.map { $0.union(hitRect) } ?? hitRect
            let before = expandedSize
            let after = apps.first { $0.id == appID }.map {
                CGSize(width: $0.expandedWidth, height: geometry.notchSize.height + $0.expandedHeight + expandedBottomPadding)
            } ?? before
            // The shape resizes quickly between apps; a bigger app waits for it, since its lists and fields (native
            // views) can't be clipped to a shape that's still growing.
            shapeAnimation = Self.switchSpring
            let grows = after.height > before.height + 1 || after.width > before.width + 1
            appContentRevealed = false
            revealTask?.cancel()
            revealTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(grows ? Self.switchGrowDelay : 0.03))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.16)) { self?.appContentRevealed = true }
            }
        }
        withAnimation(NotchStyle.snappy) {
            selectedAppID = appID
            isLauncherOpen = false
            isCommandBarShown = false
        }
    }

    // MARK: - Transients

    /// Shows `transient` until its duration passes; a newer one replaces it and restarts the timer.
    func hideTransient() {
        transientExpiry?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { transient = nil }
    }

    func show(_ transient: NotchTransient) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self.transient = transient }
        transientExpiry?.cancel()
        transientExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(transient.duration))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self?.transient = nil }
        }
    }

    // MARK: - Attention

    func handleAttention(_ attention: NotchAttention, from appID: String) {
        switch attention {
        case .pulse:
            withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) { pulsing = true }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { self?.pulsing = false }
            }
        case .expand(let duration):
            select(appID)
            guard state == .collapsed else { return }
            attentionExpansion = true
            expand()
            pendingCollapse = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, self.attentionExpansion else { return }
                self.pendingCollapse = nil
                self.collapse()
            }
        }
    }
}
