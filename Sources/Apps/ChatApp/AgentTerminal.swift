import AppKit
import NotchKit
import SwiftTerm
import SwiftUI

/// One terminal and its process. Lives as long as this object, so collapsing the notch keeps it going.
@MainActor @Observable
final class TerminalSession: Identifiable {
    let id = UUID()
    /// False once the process exits.
    private(set) var isRunning = false
    /// Title the program sets (OSC 0/2).
    private(set) var title = ""
    /// A file clicked in the output, previewed in a pane over the terminal.
    var preview: FilePreview?
    /// The folder the process is in, as of the last `refresh()` (a shell's follows `cd`).
    private(set) var currentDirectory: String?
    /// A command is running in the shell (it isn't waiting at its prompt), as of the last `refresh()`.
    private(set) var isBusy = false
    /// The folder the latest `git clone` in this terminal went into, until it's opened or dismissed.
    var clonedFolder: String?
    /// Where relative paths in the output are resolved from when the process's own directory can't be read.
    @ObservationIgnored var directory: String?
    /// Watch the output for `git clone` (shells); off for Claude's own terminal, whose stream is long and busy.
    @ObservationIgnored var detectsClones = true
    /// Goes up with every chunk the program writes, so a reader can tell the screen changed without polling slowly.
    @ObservationIgnored private(set) var outputCount = 0
    @ObservationIgnored let view: NotchTerminalView
    @ObservationIgnored private let events: TerminalEvents
    @ObservationIgnored private var cloneDetector = CloneDetector()
    /// Every key pressed in this terminal (after shortcut translation). Return true to keep it from the program.
    @ObservationIgnored var onKey: ((NSEvent) -> Bool)?
    /// The process exited.
    @ObservationIgnored var onExit: (() -> Void)?
    /// The user clicked into this terminal.
    @ObservationIgnored var onClick: (() -> Void)? {
        didSet { view.onClick = onClick }
    }
    /// ⌘T in this terminal.
    @ObservationIgnored var onNewTab: (() -> Void)? {
        didSet { view.onNewTab = onNewTab }
    }

    init() {
        view = NotchTerminalView(frame: CGRect(x: 0, y: 0, width: 680, height: 380))
        events = TerminalEvents()
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = NSColor(white: 0.92, alpha: 1)
        view.caretColor = .systemOrange
        view.optionAsMetaKey = true
        view.processDelegate = events
        events.onExit = { [weak self] in
            self?.isRunning = false
            self?.onExit?()
        }
        events.onTitle = { [weak self] title in self?.title = title }
        view.onKey = { [weak self] event in self?.onKey?(event) ?? false }
        view.workingDirectory = { [weak self] in self?.workingDirectory }
        view.onOutput = { [weak self] bytes in self?.output(bytes) }
        view.onPreviewFile = { [weak self] mention in
            withAnimation(.easeOut(duration: 0.15)) { self?.preview = FilePreview(mention: mention) }
        }
        view.dismissPopup = { [weak self] in
            guard let self, self.preview != nil else { return false }
            self.closePreview()
            return true
        }
    }

    func closePreview() {
        withAnimation(.easeOut(duration: 0.12)) { preview = nil }
    }

    /// The process's current directory (a shell's follows `cd`), else the one it started in.
    var workingDirectory: String? {
        let pid = view.process?.shellPid ?? 0
        return (isRunning ? Self.currentDirectory(of: pid) : nil) ?? directory
    }

    static func currentDirectory(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// Re-reads the folder and whether a command is running; the screens call this while they're shown.
    func refresh() {
        let folder = workingDirectory
        if folder != currentDirectory { currentDirectory = folder }
        // While a command runs it holds the terminal; at the prompt the shell's own process group does.
        let fd = view.process?.childfd ?? -1
        let busy = isRunning && fd >= 0 && tcgetpgrp(fd) != (view.process?.shellPid ?? 0)
        if busy != isBusy { isBusy = busy }
    }

    /// git prints "Cloning into 'name'..." as a clone starts; the name is relative to where it ran (this
    /// terminal's folder, as `cd` and `git clone` on one line still leave the shell in the new folder).
    private func output(_ bytes: ArraySlice<UInt8>) {
        outputCount &+= 1
        guard detectsClones else { return }
        for name in cloneDetector.feed(String(decoding: bytes, as: UTF8.self)) {
            let base = URL(fileURLWithPath: workingDirectory ?? NSHomeDirectory())
            let folder = name.hasPrefix("/") ? URL(fileURLWithPath: name) : base.appendingPathComponent(name)
            clonedFolder = folder.standardizedFileURL.path
            refresh()
        }
    }

    private static var environment: [String] {
        Terminal.getEnvironmentVariables(termName: "xterm-256color")
    }

    /// Runs `command` in a login zsh (so the user's PATH applies).
    func run(_ command: String) {
        view.startProcess(executable: "/bin/zsh", args: ["-l", "-c", command], environment: Self.environment, execName: "zsh")
        isRunning = true
    }

    /// An interactive login shell in `folder`, like a new Terminal tab.
    func runShell(in folder: String) {
        directory = folder
        view.startProcess(executable: "/bin/zsh", args: ["-l"], environment: Self.environment, execName: "-zsh",
                          currentDirectory: folder)
        isRunning = true
    }

    func stop() {
        if isRunning { view.terminate() }
        isRunning = false
    }

    /// Puts keyboard focus in this terminal.
    func focus() {
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
    }

    /// Puts keyboard focus in this terminal once it's on screen (a new tab takes a moment to be attached) — but only
    /// within a notch that already has the keyboard, so a late attempt never pulls typing out of the app you're in
    /// (the notch closed, or was only hovered open). A newer request replaces an older one.
    func focusWhenShown() {
        pendingFocus?.cancel()
        pendingFocus = Task { [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                if let window = self.view.window {
                    if Self.shouldTakeFocus(windowIsVisible: window.isVisible, windowIsKey: window.isKeyWindow) {
                        window.makeFirstResponder(self.view)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    @ObservationIgnored private var pendingFocus: Task<Void, Never>?

    static func shouldTakeFocus(windowIsVisible: Bool, windowIsKey: Bool) -> Bool {
        windowIsVisible && windowIsKey
    }

    /// The visible text (for tests and diagnostics).
    var screenText: String {
        screenLines.joined(separator: "\n")
    }

    /// The visible rows, top to bottom.
    var screenLines: [String] {
        let terminal = view.getTerminal()
        return (0..<terminal.rows).compactMap { terminal.getLine(row: $0).map { Self.text(of: $0.translateToString(trimRight: true)) } }
    }

    /// A row's text as it looks. Cells a program skipped over with cursor moves (Claude Code draws its blank space that
    /// way) come back as NULs, which show as "�" and defeat every check for leading spaces; they're spaces on screen.
    static func text(of row: String) -> String {
        guard row.contains("\0") else { return row }
        var text = row.replacingOccurrences(of: "\0", with: " ")
        while text.last == " " { text.removeLast() }
        return text
    }

    /// The last `count` lines including scrollback (a long reply's start has often scrolled off the screen).
    func recentLines(_ count: Int = 200) -> [String] {
        let text = String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self)
        var lines = text.components(separatedBy: "\n").map(Self.text(of:))
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return Array(lines.suffix(count))
    }

    /// Where the cursor is on screen: zero-based row and column.
    var cursor: (row: Int, column: Int) {
        let location = view.getTerminal().getCursorLocation()
        return (location.y, location.x)
    }
}

/// A background agent's workspace in the notch: its Claude Code terminal (`claude attach <id>`) plus any shells
/// opened alongside it in the agent's project folder.
@MainActor @Observable
final class AgentTerminal: Identifiable {
    /// A shell tab.
    struct ShellTab: Identifiable {
        let number: Int
        let session: TerminalSession
        var id: UUID { session.id }
    }

    enum Tab: Hashable {
        case claude
        case shell(UUID)
    }

    let id: String
    private(set) var agent: ClaudeAgent
    let claude = TerminalSession()
    /// The session drawn natively (the default view); Claude's terminal runs attached behind it.
    let transcript: SessionTranscript
    /// Showing the native session view rather than a terminal.
    var showsSession = true
    private(set) var shells: [ShellTab] = []
    var selected: Tab = .claude
    /// Claude on top, a shell below.
    var split = false {
        didSet { if split { showsSession = false } }  // splitting is about the terminals
    }
    /// Share of the split height given to Claude (the shell gets the rest); adjustable by dragging.
    var splitRatio: CGFloat = 0.6
    /// Called when Claude Code switches to its own agent list (← from the session); the app shows NotchMan's
    /// Overview instead.
    @ObservationIgnored var onAgentList: (() -> Void)?
    /// The user clicked into one of this workspace's terminals.
    @ObservationIgnored var onClick: (() -> Void)? {
        didSet {
            claude.onClick = onClick
            shells.forEach { $0.session.onClick = onClick }
        }
    }
    /// What you'd typed in the session view's message box and not sent, and the images going with it. Kept here
    /// (not in the view) so closing the notch or switching away keeps it, as Claude Code's own input box does.
    @ObservationIgnored var draft = ""
    @ObservationIgnored var draftImages: [URL] = []
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var nextShellNumber = 1

    init(agent: ClaudeAgent) {
        id = agent.id
        self.agent = agent
        transcript = SessionTranscript(sessionID: agent.id)
        claude.detectsClones = false
        claude.onKey = { [weak self] event in self?.keyPressed(event) ?? false }
        claude.onNewTab = { [weak self] in self?.addShell().session.focusWhenShown() }
    }

    // The Claude session is the workspace's main terminal.
    var view: NotchTerminalView { claude.view }
    var isRunning: Bool { claude.isRunning }
    var title: String { claude.title }
    var screenText: String { claude.screenText }

    /// Starts (or restarts) `claude attach` through a login shell, so the user's PATH applies.
    func start(claudePath: String) {
        guard let shortID = agent.shortID else { return }
        claude.directory = agent.cwd
        run("cd \(Shell.quote(agent.cwd)) 2>/dev/null; exec \(Shell.quote(claudePath)) attach \(Shell.quote(shortID))")
    }

    func run(_ command: String) {
        claude.run(command)
    }

    /// Ends everything in the workspace. The agent itself keeps running in the background.
    func stop() {
        claude.stop()
        shells.forEach { $0.session.stop() }
        shells.removeAll()
        selected = .claude
    }

    func update(_ agent: ClaudeAgent) {
        self.agent = agent
    }

    /// Types `text` into Claude's input and submits it, as if typed in its terminal. Several lines go in as one paste
    /// so the line breaks don't submit early.
    ///
    /// Return goes as its own keystroke a moment later: arriving in the same burst as the text, Claude Code takes it
    /// as part of a paste and puts a line break in the box instead of submitting. If the text is still sitting in
    /// the box after that, Return is pressed once more.
    func sendToClaude(_ text: String) {
        guard isRunning else { return }
        claude.view.send(data: Self.input(for: text)[...])
        transcript.expect(text)
        let probe = Self.submitProbe(for: text)
        submitting?.cancel()
        submitting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, self.isRunning else { return }
            self.claude.view.send(data: [0x0D][...])
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, self.isRunning, let probe,
                  Self.promptText(self.claude.screenLines)?.contains(probe) == true else { return }
            self.claude.view.send(data: [0x0D][...])
        }
    }

    @ObservationIgnored private var submitting: Task<Void, Never>?

    // MARK: - The reply being written

    /// The reply Claude is writing right now, read off its terminal: the session file only gets a reply once it's
    /// finished, but the terminal shows it as it streams. That's the text after the last `⏺` above the input box —
    /// unless that `⏺` is a tool call (`⏺ Bash(…)`), which the session file shows already.
    static func liveReply(_ lines: [String]) -> String? {
        let frame = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│"))
        var end = lines.count
        if let prompt = lines.lastIndex(where: { $0.trimmingCharacters(in: frame).hasPrefix("❯") }), prompt > 0,
           lines[prompt - 1].trimmingCharacters(in: .whitespaces).hasPrefix("─") {
            end = prompt - 1
        }
        guard let start = lines[..<end].lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("⏺") })
        else { return nil }
        let head = lines[start].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
        guard !isToolLine(head) else { return nil }
        // "⏺ Answered Claude's questions:" with a "⎿" result under it is a step, not a reply.
        if let next = lines[(start + 1)..<end].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           next.trimmingCharacters(in: .whitespaces).hasPrefix("⎿") { return nil }
        var body = [head]
        for line in lines[(start + 1)..<end] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Below the reply: Claude's status line, a step's result, or your next prompt echoed.
            // A rule ends it only when it spans the terminal like Claude's own frames do: a stacked table's row
            // separator (at most 40 wide) is part of the reply.
            if isStatusLine(trimmed) || trimmed.hasPrefix("⎿") || trimmed.hasPrefix("❯") || trimmed.hasPrefix("> ")
                || (ClaudePrompt.isRule(trimmed) && trimmed.count > 40) { break }
            body.append(line.hasPrefix("  ") ? String(line.dropFirst(2)) : line)
        }
        let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `Bash(swift test)`, `Update(ShelfView.swift)`, `Read 3 files (ctrl+o to expand)`.
    static func isToolLine(_ line: String) -> Bool {
        line.range(of: #"^[A-Za-z_][\w.:-]*( \(MCP\))?\("#, options: .regularExpression) != nil || line.contains("(ctrl+o")
    }

    /// Claude's spinner is up — a turn is running. It sits just above the input box (a reply's own lines further up
    /// don't count, even with a `…` in them).
    static func showsSpinner(_ lines: [String]) -> Bool {
        let frame = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│"))
        var end = lines.count
        if let prompt = lines.lastIndex(where: { $0.trimmingCharacters(in: frame).hasPrefix("❯") }), prompt > 0,
           lines[prompt - 1].trimmingCharacters(in: .whitespaces).hasPrefix("─") {
            end = prompt - 1
        }
        return lines[max(0, end - 6)..<end].contains { isWorkingLine($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Claude's spinner line under the reply (`✻ Thinking… (esc to interrupt)`).
    static func isStatusLine(_ line: String) -> Bool {
        if line.contains("esc to interrupt") { return true }
        guard let first = line.first else { return false }
        // "✻ Pondering…" while working, "✻ Brewed for 2s · done 9:23 PM" after.
        if "✻✶✳✢✽".contains(first) { return line.count > 2 }
        guard "·*∗".contains(first) else { return false }
        return line.contains("…")
    }

    /// Claude is working: its spinner line says so ("… (12s · esc to interrupt)"), not the "Brewed for 2s" after.
    static func isWorkingLine(_ line: String) -> Bool {
        guard isStatusLine(line) else { return false }
        return line.contains("…") || line.contains("esc to interrupt")
    }

    /// Whether the terminal's (rendered) reply is one the session file already has: compared on letters and digits
    /// only, since the terminal shows Markdown without its `**` and backticks.
    static func reply(_ live: String, isIn replies: [String]) -> Bool {
        let key = String(alphanumerics(live).prefix(40))
        guard !key.isEmpty else { return true }
        return replies.contains { alphanumerics($0).contains(key) }
    }

    private static func alphanumerics(_ text: String) -> String {
        String(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)).lowercased()
    }

    /// What Claude's input box holds right now: the text after `❯` on its last prompt line.
    static func promptText(_ lines: [String]) -> String? {
        // The marker may sit inside a box (`│ ❯ text │`).
        let frame = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│"))
        guard let line = lines.last(where: { $0.trimmingCharacters(in: frame).hasPrefix("❯") }) else { return nil }
        let text = line.trimmingCharacters(in: frame).dropFirst().trimmingCharacters(in: frame)
        return text.isEmpty ? nil : text
    }

    /// Claude's hint in an empty input box ("Try "edit <filepath> to…"").
    static func isPlaceholder(_ text: String) -> Bool {
        text.hasPrefix("Try \"") || text.hasPrefix("Try '")
    }

    /// A bit of the message to look for in the box afterwards (one line only; a paste shows as "[Pasted text…]").
    static func submitProbe(for text: String) -> String? {
        guard !text.contains("\n") else { return nil }
        let probe = String(text.prefix(24)).trimmingCharacters(in: .whitespaces)
        return probe.count >= 3 ? probe : nil
    }

    /// Claude's input box is on screen (its session view, not its agent list or a dialog).
    var isAtPrompt: Bool {
        guard isRunning else { return false }
        return Self.showsInputBox(claude.screenLines)
    }

    /// The `❯` input box, ruled off above, with no menu over it. A `❯` alone isn't enough: past prompts echoed in
    /// the history and a menu's selected row start with one too, and text typed then would be lost or pick an option.
    static func showsInputBox(_ lines: [String]) -> Bool {
        let frame = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│"))
        guard !isClaudeAgentList(lines.joined(separator: "\n")), ClaudePrompt.parse(lines) == nil,
              let prompt = lines.lastIndex(where: { $0.trimmingCharacters(in: frame).hasPrefix("❯") }), prompt > 0
        else { return false }
        let above = lines[prompt - 1].trimmingCharacters(in: .whitespaces)
        return above.hasPrefix("─") || above.hasPrefix("╭")
    }

    /// The text as typed (several lines as one bracketed paste), without the Return that submits it.
    static func input(for text: String) -> [UInt8] {
        let body = Array(text.utf8)
        return text.contains("\n") ? [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] + body + [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]
                                   : body
    }

    /// Focuses whichever terminal is selected.
    func focus() {
        selectedSession.focus()
    }

    // MARK: - Shells

    /// Opens an interactive shell in the agent's project folder and selects it.
    @discardableResult
    func addShell() -> ShellTab {
        let session = TerminalSession()
        let shell = ShellTab(number: nextShellNumber, session: session)
        nextShellNumber += 1
        session.onExit = { [weak self] in self?.removeShell(shell.id) }  // `exit` closes the tab
        session.onClick = onClick
        session.onNewTab = { [weak self] in self?.addShell().session.focusWhenShown() }
        session.runShell(in: agent.cwd)
        shells.append(shell)
        selected = .shell(shell.id)
        return shell
    }

    /// Runs `command` in a shell in the project folder and shows it: a shell tab that's sitting at its prompt if
    /// there is one, else a new tab (zsh reads it once it's up).
    func runInShell(_ command: String) {
        shells.forEach { $0.session.refresh() }
        let shell = shells.last { $0.session.isRunning && !$0.session.isBusy } ?? addShell()
        shell.session.view.send(data: Self.input(for: command)[...])
        shell.session.view.send(data: [0x0D][...])
        selected = .shell(shell.id)
        showsSession = false
        shell.session.focusWhenShown()
    }

    func closeShell(_ id: UUID) {
        shells.first { $0.id == id }?.session.stop()
        removeShell(id)
    }

    private func removeShell(_ id: UUID) {
        guard let index = shells.firstIndex(where: { $0.id == id }) else { return }
        shells.remove(at: index)
        if selected == .shell(id) {
            // Select a neighbouring shell, or Claude when none are left.
            let neighbour = shells.indices.contains(index) ? shells[index] : shells.last
            selected = neighbour.map { .shell($0.id) } ?? .claude
        }
        if shells.isEmpty { split = false }
    }

    var selectedSession: TerminalSession {
        if case .shell(let id) = selected, let shell = shells.first(where: { $0.id == id }) { return shell.session }
        return claude
    }

    /// The shell shown under Claude in split view: the selected one, else the most recent.
    var splitShell: ShellTab? {
        if case .shell(let id) = selected, let shell = shells.first(where: { $0.id == id }) { return shell }
        return shells.last
    }

    // MARK: - ← out of the session

    /// ← either moves the cursor (while editing) or makes Claude Code open its agent list. With the caret at the
    /// start of Claude's input box there's nowhere left to move, so go straight to NotchMan's Overview and keep the
    /// key from Claude (no flash of its list, and the session stays attached). Otherwise let it through, and if
    /// Claude's agent list appears anyway, hand over then. Returns true when the key was taken.
    private func keyPressed(_ event: NSEvent) -> Bool {
        let plainLeftArrow = event.keyCode == TerminalKeyMap.KeyCode.left
            && event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty
        guard plainLeftArrow, isRunning else { return false }
        watch?.cancel()
        let cursor = claude.cursor
        if Self.caretAtPromptStart(lines: claude.screenLines, cursorRow: cursor.row, cursorColumn: cursor.column) {
            onAgentList?()
            return true
        }
        watch = Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(25))
                guard let self, !Task.isCancelled else { return }
                if Self.isClaudeAgentList(self.screenText) {
                    // Enter returns Claude to the session, so reopening shows it rather than Claude's list.
                    self.claude.view.send(data: [0x0D][...])
                    self.onAgentList?()
                    return
                }
            }
        }
        return false
    }

    /// Claude Code's input line starts with `❯` under a rule (`────`). True when the cursor sits on that line at or
    /// before the first character after `❯ `, i.e. ← can't move it any further left.
    static func caretAtPromptStart(lines: [String], cursorRow: Int, cursorColumn: Int) -> Bool {
        guard lines.indices.contains(cursorRow), cursorRow > 0 else { return false }
        let line = Array(lines[cursorRow])
        guard let marker = line.firstIndex(of: "❯"),
              line[..<marker].allSatisfy({ $0 == " " || $0 == "│" }) else { return false }
        let ruleAbove = lines[cursorRow - 1].trimmingCharacters(in: .whitespaces)
        guard ruleAbove.hasPrefix("─") else { return false }
        return cursorColumn <= marker + 2
    }

    /// Claude Code's agent list (what `claude attach` shows after ←), recognized by its prompt and footer.
    static func isClaudeAgentList(_ screen: String) -> Bool {
        screen.contains("describe a task for a new session") && screen.contains("enter to return")
    }
}

/// Terminal view that takes keyboard focus when clicked, even inside the non-activating notch panel, and
/// translates macOS editing shortcuts into what terminal programs expect (see `TerminalKeyMap`).
final class NotchTerminalView: LocalProcessTerminalView, NotchTypingView {
    /// Sees every key pressed in this terminal (after our shortcut translation); true keeps it from the program.
    var onKey: ((NSEvent) -> Bool)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The user clicked into this terminal (to type).
    var onClick: (() -> Void)?
    /// A click on a file path: preview it.
    var onPreviewFile: ((FileMention) -> Void)?
    /// Relative paths in the output are relative to this.
    var workingDirectory: (() -> String?)?
    /// Esc closes a popup over the terminal, if one is showing, instead of reaching the program.
    var dismissPopup: (() -> Bool)?
    /// ⌘T opens another terminal tab, where the screen offers one.
    var onNewTab: (() -> Void)?
    /// The process's output, as it arrives (before it's drawn).
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    private var commandClicked = false
    private var suppressLinkOpen = false
    private var mouseDownPoint: CGPoint?

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        onClick?()
        mouseDownPoint = event.locationInWindow
        super.mouseDown(with: event)
    }

    /// What a click on a file path in the output does.
    enum PathClick: Equatable {
        case preview
        case openInApp
        case none
    }

    /// A plain click (not a drag to select, not a double-click) previews the file; ⌘-click opens it in its app.
    /// While the program uses the mouse itself, plain clicks are its own, so ⌘-click previews instead.
    static func pathClick(command: Bool, otherModifiers: Bool, clickCount: Int, dragged: Bool,
                          programUsesMouse: Bool) -> PathClick {
        guard !otherModifiers, !dragged, clickCount == 1 else { return .none }
        if programUsesMouse { return command ? .preview : .none }
        return command ? .openInApp : .preview
    }

    /// SwiftTerm's own link detection only knows paths with a `/` and opens them relative to NotchMan rather than the
    /// terminal, so look up the word under the cursor first.
    override func mouseUp(with event: NSEvent) {
        commandClicked = false
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let dragged = mouseDownPoint.map { hypot($0.x - event.locationInWindow.x, $0.y - event.locationInWindow.y) > 3 }
            ?? false
        let action = Self.pathClick(command: modifiers.contains(.command), otherModifiers: !modifiers.subtracting(.command).isEmpty,
                                    clickCount: event.clickCount, dragged: dragged,
                                    programUsesMouse: getTerminal().mouseMode != .off)
        guard action != .none, let hit = cell(at: event) else {
            super.mouseUp(with: event)
            return
        }
        commandClicked = action == .openInApp
        guard let mention = fileMention(row: hit.screenRow, column: hit.column) else {
            super.mouseUp(with: event)  // URLs: SwiftTerm opens them on ⌘-click (through requestOpenLink below)
            return
        }
        // Still let SwiftTerm finish the click (mouse reporting, selection state), without opening anything.
        suppressLinkOpen = true
        super.mouseUp(with: event)
        suppressLinkOpen = false
        commandClicked = false
        switch action {
        case .preview: onPreviewFile?(mention)
        case .openInApp: NSWorkspace.shared.open(mention.url)
        case .none: break
        }
    }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard !suppressLinkOpen else { return }
        if commandClicked, let mention = FileMentions.resolve(link, in: workingDirectory?()) {
            NSWorkspace.shared.open(mention.url)
            return
        }
        super.requestOpenLink(source: source, link: link, params: params)
    }

    /// The visible cell under the mouse.
    private func cell(at event: NSEvent) -> (screenRow: Int, column: Int)? {
        let terminal = getTerminal()
        guard terminal.rows > 0, terminal.cols > 0 else { return nil }
        // Matches SwiftTerm's cell size: rows from its frame size, columns from the font's advance snapped to
        // the pixel grid.
        let cellHeight = getOptimalFrameSize().height / CGFloat(terminal.rows)
        let scale = window?.backingScaleFactor ?? 2
        let cellWidth = (font.advancement(forGlyph: font.glyph(withName: "W")).width * scale).rounded() / scale
        guard cellHeight > 0, cellWidth > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let screenRow = min(max(Int((frame.height - point.y) / cellHeight), 0), terminal.rows - 1)
        let column = min(max(Int(point.x / cellWidth), 0), terminal.cols - 1)
        return (screenRow, column)
    }

    /// The existing file named at a visible cell, following a path the terminal wrapped across rows.
    private func fileMention(row: Int, column: Int) -> FileMention? {
        let terminal = getTerminal()
        func cells(_ row: Int) -> [Character]? {
            guard let line = terminal.getLine(row: row) else { return nil }
            return (0..<min(line.count, terminal.cols)).map { line[$0].getCharacter() }
        }
        guard var text = cells(row) else { return nil }
        var offset = column
        var first = row
        while terminal.getLine(row: first)?.isWrapped == true, let previous = cells(first - 1) {
            text = previous + text
            offset += previous.count
            first -= 1
        }
        var next = row + 1
        while terminal.getLine(row: next)?.isWrapped == true, let more = cells(next) {
            text += more
            next += 1
        }
        guard let token = FileMentions.token(in: text, at: offset) else { return nil }
        return FileMentions.resolve(token, in: workingDirectory?())
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        onOutput?(slice)
        super.dataReceived(slice: slice)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Self.installKeyMonitor()
    }

    /// SwiftTerm's keyDown can't be overridden, so translate shortcuts just before AppKit dispatches them
    /// (this also runs before the Edit menu, which keeps ⌘C/⌘V/⌘A since we don't map those).
    private static var keyMonitor: Any?

    private static func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let terminal = event.window?.firstResponder as? NotchTerminalView else { return false }
                if event.keyCode == 53, terminal.dismissPopup?() == true { return true }  // Esc
                if let newTab = terminal.onNewTab, event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "t" {
                    newTab()
                    return true
                }
                if terminal.handle(event) { return true }
                return terminal.onKey?(event) ?? false
            }
            return handled ? nil : event
        }
    }

    /// Sends our translation of `event`, if it's one of the mapped shortcuts.
    func handle(_ event: NSEvent) -> Bool {
        let kittyActive = !getTerminal().keyboardEnhancementFlags.isEmpty
        switch TerminalKeyMap.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                     modifiers: event.modifierFlags, kittyKeyboard: kittyActive) {
        case .send(let bytes):
            send(data: bytes[...])
            return true
        case .clear:
            // Like Terminal's ⌘K: drop the scrollback, and ask the program to redraw a clean screen (Ctrl-L).
            getTerminal().clearScrollback()
            send(data: [0x0c][...])
            return true
        case nil:
            return false
        }
    }
}

/// macOS editing shortcuts → terminal input, matching Terminal/iTerm2 conventions (and Claude Code's
/// `/terminal-setup`, which binds ⇧↩ to ESC+Return for a newline).
enum TerminalKeyMap {
    enum Action: Equatable {
        case send([UInt8])
        case clear
    }

    enum KeyCode {
        static let returnKey: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let delete: UInt16 = 51
        static let forwardDelete: UInt16 = 117
        static let left: UInt16 = 123
        static let right: UInt16 = 124
    }

    static func action(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
                       kittyKeyboard: Bool) -> Action? {
        let mods = modifiers.intersection([.command, .option, .shift, .control])
        switch (keyCode, mods) {
        case (KeyCode.returnKey, [.shift]), (KeyCode.keypadEnter, [.shift]):
            // With the kitty keyboard protocol on, the terminal already encodes ⇧↩ unambiguously.
            return kittyKeyboard ? nil : .send([0x1B, 0x0D])        // ESC CR: newline, don't submit
        case (KeyCode.delete, [.command]):
            return .send([0x15])                                   // Ctrl-U: delete to line start
        case (KeyCode.delete, [.option]):
            return .send([0x1B, 0x7F])                             // ESC DEL: delete previous word
        case (KeyCode.forwardDelete, [.command]):
            return .send([0x0B])                                   // Ctrl-K: delete to line end
        case (KeyCode.forwardDelete, [.option]):
            return .send([0x1B, 0x64])                             // ESC d: delete next word
        case (KeyCode.left, [.command]):
            return .send([0x01])                                   // Ctrl-A: line start
        case (KeyCode.right, [.command]):
            return .send([0x05])                                   // Ctrl-E: line end
        case (KeyCode.left, [.option]):
            return .send([0x1B, 0x62])                             // ESC b: word back
        case (KeyCode.right, [.option]):
            return .send([0x1B, 0x66])                             // ESC f: word forward
        default:
            if mods == [.command], characters?.lowercased() == "k" { return .clear }
            return nil
        }
    }
}

/// Process callbacks from SwiftTerm.
private final class TerminalEvents: LocalProcessTerminalViewDelegate {
    var onExit: (@MainActor () -> Void)?
    var onTitle: (@MainActor (String) -> Void)?

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let onTitle = self.onTitle
        DispatchQueue.main.async { MainActor.assumeIsolated { onTitle?(title) } }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let onExit = self.onExit
        DispatchQueue.main.async { MainActor.assumeIsolated { onExit?() } }
    }
}

/// The in-notch workspace screen: header (back, name, tabs, split, Open in Terminal, close), then the
/// selected terminal — or Claude on top and a shell below when split.
struct AgentTerminalScreen: View {
    let app: ChatApp
    @Bindable var terminal: AgentTerminal

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if terminal.showsSession && !terminal.split {
                AgentSessionView(app: app, terminal: terminal)
            } else if terminal.split, let shell = terminal.splitShell {
                // Explicit heights: letting the stack divide the space squeezed the shell to a sliver.
                GeometryReader { geo in
                    let heights = SplitLayout.heights(total: geo.size.height, ratio: terminal.splitRatio)
                    VStack(spacing: 0) {
                        pane(terminal.claude, detachedOverlay: true)
                            .frame(height: heights.top)
                        SplitHandle(ratio: $terminal.splitRatio, total: geo.size.height)
                        pane(shell.session, detachedOverlay: false)
                            .frame(height: heights.bottom)
                    }
                }
            } else {
                switch terminal.selected {
                case .claude:
                    pane(terminal.claude, detachedOverlay: true)
                case .shell:
                    pane(terminal.selectedSession, detachedOverlay: false).id(terminal.selectedSession.id)
                }
            }
        }
        .task {
            // Keeps each terminal's folder and busy state current (for the clone banner).
            while !Task.isCancelled {
                ([terminal.claude] + terminal.shells.map(\.session)).forEach { $0.refresh() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { app.backToOverview() } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .help("Back to Overview (terminals keep running)")

            VStack(alignment: .leading, spacing: 0) {
                Text(terminal.transcript.title ?? terminal.agent.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(terminal.agent.project + " · " + Self.status(terminal.agent))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1)
            .frame(maxWidth: 170, alignment: .leading)

            TerminalTabs(terminal: terminal)

            Spacer(minLength: 4)

            iconButton(terminal.split ? "rectangle" : "rectangle.split.1x2",
                       help: terminal.split ? "Show one terminal" : "Split: Claude above a shell") {
                if terminal.shells.isEmpty { terminal.addShell() }
                terminal.split.toggle()
                terminal.showsSession = false
            }
            iconButton("macwindow", help: "Detach here and attach Claude in a new Terminal window") {
                app.openInTerminalApp(terminal.agent)
            }
            iconButton("xmark", help: "Close these terminals (the agent keeps running)") {
                app.closeTerminal(terminal.id)
            }
        }
    }

    static func status(_ agent: ClaudeAgent) -> String {
        switch agent.phase {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.7))
        .help(help)
    }

    private func pane(_ session: TerminalSession, detachedOverlay: Bool) -> some View {
        ZStack {
            // Not focused automatically: you click in to type (which also keeps the notch open).
            NSViewHost(view: session.view)
            if let preview = session.preview {
                FilePreviewOverlay(preview: preview, close: session.closePreview)
                    .id(preview.id)
            }
            CloneBanner(app: app, session: session)
            if detachedOverlay && !session.isRunning {
                VStack(spacing: 8) {
                    Text("Detached from \(terminal.agent.name).")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                    HStack {
                        Button("Reattach") { app.reattach(terminal) }
                        Button("Back to Overview") { app.closeTerminal(terminal.id) }
                    }
                    .controlSize(.small)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.85)))
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(.white.opacity(session === terminal.selectedSession && terminal.split ? 0.3 : 0.12)))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            // Clicking a pane in split view selects it.
            if session === terminal.claude {
                terminal.selected = .claude
            } else if let shell = terminal.shells.first(where: { $0.session === session }) {
                terminal.selected = .shell(shell.id)
            }
        })
    }
}

/// Pane heights for the split view.
enum SplitLayout {
    static let handleHeight: CGFloat = 10
    /// Each pane keeps at least this much (about 8 rows of 12pt text plus padding).
    static let minimumPane: CGFloat = 130

    static func heights(total: CGFloat, ratio: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let available = max(total - handleHeight, 0)
        guard available >= minimumPane * 2 else { return (available / 2, available / 2) }
        let top = min(max(available * ratio, minimumPane), available - minimumPane)
        return (top, available - top)
    }
}

/// Drag to resize the split.
private struct SplitHandle: View {
    @Binding var ratio: CGFloat
    let total: CGFloat
    @State private var startRatio: CGFloat?
    @State private var hovering = false

    var body: some View {
        Capsule()
            .fill(.white.opacity(hovering ? 0.5 : 0.25))
            .frame(width: 44, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: SplitLayout.handleHeight)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = startRatio ?? ratio
                    startRatio = start
                    let available = max(total - SplitLayout.handleHeight, 1)
                    ratio = min(max(start + drag.translation.height / available, 0.2), 0.8)
                }
                .onEnded { _ in startRatio = nil })
            .help("Drag to resize")
    }
}

/// Claude | Shell 1 | Shell 2 | + — the agent's terminals.
private struct TerminalTabs: View {
    @Bindable var terminal: AgentTerminal

    var body: some View {
        HStack(spacing: 2) {
            sessionTab
            tab(.claude, title: "Terminal", running: terminal.claude.isRunning, closable: nil)
            ForEach(terminal.shells) { shell in
                tab(.shell(shell.id), title: "Shell \(shell.number)", running: true, closable: shell.id)
            }
            Button {
                terminal.addShell()
                terminal.showsSession = false
            } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .help("New shell in \(terminal.agent.project)")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.08)))
    }

    /// The native view of the session.
    private var sessionTab: some View {
        let selected = terminal.showsSession && !terminal.split
        return HStack(spacing: 4) {
            Image(systemName: "sparkle").font(.system(size: 9)).foregroundStyle(.orange)
            Text("Session")
        }
        .font(.system(size: 11, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .white : .white.opacity(0.65))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(selected ? 0.2 : 0)))
        .contentShape(Rectangle())
        .onTapGesture {
            terminal.split = false
            terminal.showsSession = true
        }
    }

    private func tab(_ id: AgentTerminal.Tab, title: String, running: Bool, closable: UUID?) -> some View {
        let selected = !terminal.showsSession && terminal.selected == id
        return HStack(spacing: 4) {
            Image(systemName: "terminal")
                .font(.system(size: 9))
                .foregroundStyle(id == .claude ? .orange : .white.opacity(0.6))
            Text(title)
            if let closable {
                Button { terminal.closeShell(closable) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.5))
                .help("Close this shell")
            }
        }
        .font(.system(size: 11, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .white : .white.opacity(running ? 0.65 : 0.35))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(selected ? 0.2 : 0)))
        .contentShape(Rectangle())
        .onTapGesture {
            terminal.selected = id
            terminal.showsSession = false
        }
    }
}

/// Hosts a long-lived AppKit view (a terminal or web view) that outlives SwiftUI's containers: it survives the
/// notch collapsing and moves between layouts (e.g. split ↔ single pane).
///
/// - The most recently created container owns the view. When a layout changes, the old container can get one
///   last update after the new one took the view; without ownership it would pull the view back and then be
///   discarded with it, leaving a blank pane.
/// - The view is only attached once its container has a real size. A zero-size moment makes web pages clamp
///   their scroll position to the top and makes terminals resize to zero columns.
struct NSViewHost: NSViewRepresentable {
    let view: NSView
    var onAttach: (() -> Void)?

    @MainActor fileprivate static var owners: [ObjectIdentifier: ObjectIdentifier] = [:]

    func makeNSView(context: Context) -> HostContainer {
        let container = HostContainer()
        Self.owners[ObjectIdentifier(view)] = ObjectIdentifier(container)
        container.hosted = view
        container.onAttach = onAttach
        container.needsLayout = true
        return container
    }

    func updateNSView(_ container: HostContainer, context: Context) {
        container.onAttach = onAttach
        guard Self.owns(container, view), view.superview !== container else { return }
        container.needsLayout = true
    }

    static func dismantleNSView(_ container: HostContainer, coordinator: ()) {
        // Release ownership only if this container still holds it.
        for (key, owner) in owners where owner == ObjectIdentifier(container) { owners[key] = nil }
    }

    /// Whether `container` currently owns `view`.
    @MainActor static func owns(_ container: NSView, _ view: NSView) -> Bool {
        owners[ObjectIdentifier(view)] == ObjectIdentifier(container)
    }
}

/// Container that takes its hosted view once it has been laid out at a real size.
final class HostContainer: NSView {
    weak var hosted: NSView?
    var onAttach: (() -> Void)?

    override func layout() {
        super.layout()
        guard let hosted, bounds.width > 1, bounds.height > 1, NSViewHost.owns(self, hosted) else { return }
        if hosted.superview !== self {
            subviews.forEach { $0.removeFromSuperview() }
            hosted.removeFromSuperview()
            hosted.frame = bounds
            hosted.autoresizingMask = [.width, .height]
            addSubview(hosted)
            if let onAttach { DispatchQueue.main.async { onAttach() } }
        }
    }
}
