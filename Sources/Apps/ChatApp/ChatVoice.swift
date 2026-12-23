import Foundation
import NotchKit

/// Reads the end of a session file for the answer to one message: from when it was sent to the end of that turn.
struct AwaitedReply {
    enum Outcome: Equatable {
        case replied(String)
        /// The turn ended with nothing said (it was interrupted).
        case nothing
    }

    private var parser = TranscriptParser()
    private let key: String
    /// The entries there were when the message was logged; its answer comes after them.
    private var start: Int?

    init(to text: String) { key = String(Self.letters(text).prefix(80)) }

    /// Takes in what the file gained. Nil until the turn that has the message in it is over; a message sent mid-turn
    /// is logged only once Claude takes it in, so an earlier turn ending isn't it.
    mutating func feed(_ data: Data) -> Outcome? {
        parser.feed(data)
        if start == nil {
            start = parser.entries.lastIndex { entry in
                if case .prompt(let text) = entry.kind { Self.letters(text).contains(key) } else { false }
            }.map { $0 + 1 }
            // Taken back with Esc before it was answered: it's gone from the entries again.
            if start == nil, let withdrawn = parser.withdrawnPrompt, Self.letters(withdrawn).contains(key) { return .nothing }
        }
        guard let start, parser.turnOpen == false else { return nil }
        guard !parser.wasInterrupted else { return .nothing }  // what it had written by then isn't an answer
        for entry in parser.entries.dropFirst(start).reversed() {
            if case .reply(let text) = entry.kind { return .replied(text) }
        }
        return .nothing
    }

    private static func letters(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Your sessions by voice: talking to one, interrupting one, and saying what happened in the others.
extension ChatApp {
    /// A turn shorter than this isn't news when it ends: you've hardly looked away.
    static let newsworthyTurn: TimeInterval = 20

    func connectVoice() {
        let voice = SpokenSessions.shared
        voice.list = { [weak self] in (self?.agentMonitor?.agents ?? []).map(Self.spoken) }
        voice.ask = { [weak self] id, text in
            guard let self else { throw CancellationError() }
            return try await self.ask(id, text)
        }
        voice.interrupt = { [weak self] id in try await self?.interrupt(id) }
    }

    static func spoken(_ agent: ClaudeAgent) -> SpokenSession {
        let phase: SpokenSession.Phase = switch agent.phase {
        case .needsYou: .needsYou
        case .working: .working
        case .done, .idle: .idle
        }
        return SpokenSession(id: agent.id, name: agent.name, project: agent.project, phase: phase,
                             canTalk: agent.kind == .background && agent.shortID != nil)
    }

    private func failure(_ text: String) -> Error { Shell.ShellError.failed(text) }

    private func reachable(_ id: String) throws -> ClaudeAgent {
        guard let agent = agentMonitor?.agents.first(where: { $0.id == id }) else {
            throw failure("That session isn't there any more.")
        }
        return agent
    }

    /// The session's terminal, attached in the background if it isn't, once `ready` says its screen is.
    private func attached(_ agent: ClaudeAgent, until ready: (AgentTerminal) -> Bool) async throws -> AgentTerminal? {
        let terminal = workspace(for: agent)
        if !terminal.isRunning { reattach(terminal) }
        for _ in 0..<60 {
            if ready(terminal) { return terminal }
            try await Task.sleep(for: .milliseconds(150))
        }
        return nil
    }

    /// Types `text` into a session and waits for its answer, however long the turn takes. Cancelling stops the wait,
    /// not the session.
    func ask(_ id: String, _ text: String) async throws -> String {
        let agent = try reachable(id)
        let name = Self.spoken(agent).spoken
        if approvals.contains(where: { $0.sessionID == id }) {
            throw failure("\(name) is waiting for permission. Say yes or no to that first.")
        }
        guard let terminal = try await attached(agent, until: \.isAtPrompt) else {
            throw failure("\(name) isn't ready for a message. It may be asking you something; open it to see.")
        }
        let file = SessionTranscript.find(sessionID: id, in: UsageScanner.projectsDirectory)
        var offset = file.map(Self.size) ?? 0
        voiceStopped.remove(id)
        voiceWaits[id, default: 0] += 1
        defer { voiceWaits[id, default: 1] -= 1 }
        // Text left in Claude's box (a message it gave back, a suggestion) would become the start of this one.
        if Self.typed(in: terminal) != nil {
            terminal.claude.view.send(data: [0x15][...])  // ⌃U
            try await Task.sleep(for: .milliseconds(150))
        }
        terminal.sendToClaude(text)
        markSeen(agent)

        var awaited = AwaitedReply(to: text)
        var last: AwaitedReply.Outcome?
        while true {
            try await Task.sleep(for: .milliseconds(500))
            if voiceStopped.contains(id) { throw CancellationError() }  // you know: you stopped it
            guard let file = file ?? SessionTranscript.find(sessionID: id, in: UsageScanner.projectsDirectory) else { continue }
            let data = Self.read(file, from: offset)
            offset += UInt64(data.count)
            let outcome = awaited.feed(data)
            // The same twice in a row: the last lines of a turn can be written a moment apart.
            if let outcome, outcome == last {
                voiceRepliedAt[id] = Date()
                switch outcome {
                case .replied(let reply): return reply
                case .nothing: throw failure("\(name) stopped without answering.")
                }
            }
            last = outcome
            if agentMonitor?.agents.contains(where: { $0.id == id }) != true {
                throw failure("\(name) isn't there any more.")
            }
        }
    }

    /// Esc in the session: ends the turn it's on and leaves the session open.
    func interrupt(_ id: String) async throws {
        let agent = try reachable(id)
        let name = Self.spoken(agent).spoken
        // A permission question or a menu is up, or the input box is: either way Esc is Claude's to take.
        let terminal = try await attached(agent) {
            $0.isAtPrompt || ($0.isRunning && ClaudePrompt.parse($0.claude.screenLines) != nil)
        }
        guard let terminal else { throw failure("Couldn't reach \(name).") }
        let typed = Self.typed(in: terminal)
        voiceStopped.insert(id)
        terminal.claude.view.send(data: [0x1B][...])
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(250))
            if TurnState.ended(sessionID: id) || (terminal.isAtPrompt && !AgentTerminal.showsSpinner(terminal.claude.screenLines)) {
                // A message it hadn't answered yet goes back in the input box, where the next one would run into it.
                try await Task.sleep(for: .milliseconds(300))
                if let left = Self.typed(in: terminal), left != typed { terminal.claude.view.send(data: [0x15][...]) }
                voiceRepliedAt[id] = Date()  // you stopped it: "it's done" isn't news
                Task { await agentMonitor?.refresh() }
                return
            }
        }
        throw failure("\(name) is still going. Open it to stop it.")
    }

    /// What's in Claude's input box, if anything.
    private static func typed(in terminal: AgentTerminal) -> String? {
        AgentTerminal.promptText(terminal.claude.screenLines).flatMap { AgentTerminal.isPlaceholder($0) ? nil : $0 }
    }

    private static func size(_ file: URL) -> UInt64 {
        // Asked of the file system each time: a URL keeps the size it first saw.
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private static func read(_ file: URL, from offset: UInt64) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return Data() }
        return (try? handle.readToEnd()) ?? Data()
    }

    // MARK: - News

    /// A session finished or stopped to ask you something.
    func announce(_ event: AgentEvent) {
        let agent = event.agent, id = agent.id
        let who = Self.spoken(agent).spoken
        switch event {
        case .needsYou:
            // A permission request says what it wants itself (`announce(_:from:)`).
            SpokenSessions.shared.announce(SpokenUpdate(kind: .asks, sessionID: id, who: who, line: "\(who) needs you.") { [weak self] in
                self?.agentMonitor?.agents.first { $0.id == id }?.phase == .needsYou
                    && self?.approvals.contains { $0.sessionID == id } != true
            })
        case .finished:
            // Its answer is being read out already, or it was a moment ago.
            guard voiceWaits[id, default: 0] == 0, Date().timeIntervalSince(voiceRepliedAt[id] ?? .distantPast) > 30,
                  agentMonitor?.lastTurn[id] ?? 0 >= Self.newsworthyTurn else { return }
            SpokenSessions.shared.announce(SpokenUpdate(kind: .done, sessionID: id, who: who, line: "\(who) is done.") { [weak self] in
                self?.agentMonitor?.agents.first { $0.id == id }?.phase != .working
            })
        }
    }

    /// A session wants permission for something.
    func announce(_ request: ApprovalRequest, from agent: ClaudeAgent?) {
        let who = agent.map { Self.spoken($0).spoken } ?? request.project
        SpokenSessions.shared.announce(SpokenUpdate(kind: .asks, sessionID: request.sessionID, who: who,
                                                    line: "\(who) \(Self.wants(request)).") { [weak self] in
            self?.approvals.contains { $0.id == request.id } == true
        })
    }

    func announceStuck(_ agent: ClaudeAgent) {
        let id = agent.id, who = Self.spoken(agent).spoken
        SpokenSessions.shared.announce(SpokenUpdate(kind: .stuck, sessionID: id, who: who, line: "\(who) looks stuck.") { [weak self] in
            self?.stuck[id] != nil
        })
    }

    /// "wants to push to git", "wants to edit a file".
    static func wants(_ request: ApprovalRequest) -> String {
        switch request.toolName {
        case "Bash":
            let pushes = request.summary.range(of: #"\bgit\s+push\b"#, options: .regularExpression) != nil
            return pushes ? "wants to push to git" : "wants to run a command"
        case "Edit", "MultiEdit", "NotebookEdit": return "wants to edit a file"
        case "Write": return "wants to write a file"
        case "Read": return "wants to read a file"
        case "WebFetch", "WebSearch": return "wants to look something up online"
        case "ExitPlanMode": return "has a plan for you to read"
        case "AskUserQuestion": return "has a question for you"
        default: return "needs your permission"
        }
    }
}
