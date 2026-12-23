import Foundation
import NotchKit

/// "Do it": Claude Code acting on your Mac for a request from the command bar or your voice. It runs `claude -p` in
/// your home folder with Bash (for `open`, `osascript`, `shortcuts`) and your MCP tools, but every command that isn't
/// plainly harmless goes through a PreToolUse hook to NotchMan first, and waits for Allow, Always or Deny in the bar.
/// It can't edit files. A request within a few minutes of the last one continues the same conversation, so "now
/// make it louder" works.
@MainActor
final class MacAssistant {
    /// The conversation follow-ups continue, and when it was last used.
    private(set) var sessionID: String?
    private var lastUsed: Date?
    /// Requests it asked about that are waiting in the bar.
    var waitingIDs: Set<String> = []
    /// You asked for a Claude Code session in this conversation (see `AssistantSession.asked`).
    var wantsSession = false
    /// What was asked, and the repos on this Mac: a clone of one you have is refused unless you asked for it.
    var request = ""
    var projects: [LocalProject] = []

    static let gatePath = "/assistant-gate"
    /// What Do it replies when a request is ChatGPT's (see the prompt).
    static let handOffMarker = "HANDOFF_CHATGPT"
    static let followUpWindow: TimeInterval = 5 * 60
    static let modelKey = "assistant.model"
    static let alwaysKey = "assistant.alwaysAllowed"

    /// The conversation to continue, or a new one; (id, resumes).
    func session(now: Date = Date()) -> (id: String, resumes: Bool) {
        if let sessionID, let lastUsed, now.timeIntervalSince(lastUsed) < Self.followUpWindow {
            self.lastUsed = now
            return (sessionID, true)
        }
        let id = UUID().uuidString.lowercased()
        sessionID = id
        lastUsed = now
        return (id, false)
    }

    func forget() {
        sessionID = nil
        lastUsed = nil
    }

    static var model: String {
        UserDefaults.standard.string(forKey: modelKey) ?? "sonnet"
    }

    // MARK: Arguments

    static func arguments(request: String, frontmostApp: String?, session: (id: String, resumes: Bool), model: String,
                          token: String, port: UInt16 = HookServer.port, screen: String = "",
                          projects: String = NSHomeDirectory(), local: [LocalProject] = []) -> [String] {
        var arguments = ["-p", prompt.render(["app": frontmostApp.map { "The user is in \($0)." } ?? "", "request": request,
                                              "screen": screen, "projects": projects,
                                              "local": LocalProject.list(local)]),
                         "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                         "--model", model, "--max-turns", "12",
                         // Only the built-in tools it uses, and none of your skills or slash commands (they slow its
                         // start). Your connectors (Trello, Notion, … from claude.ai) stay: that's how it reaches them.
                         "--tools", "Bash,Read,Glob,Grep,WebSearch,WebFetch",
                         "--disable-slash-commands", "--exclude-dynamic-system-prompt-sections",
                         "--allowedTools", "Read,Glob,Grep,WebSearch,WebFetch",
                         "--disallowedTools", "Edit,Write,MultiEdit,NotebookEdit",
                         "--add-dir", ScreenLook.folder.path,
                         "--settings", gateSettings(token: token, port: port)]
        arguments += session.resumes ? ["--resume", session.id] : ["--session-id", session.id]
        return arguments
    }

    /// `--settings` JSON: a PreToolUse HTTP hook on Bash and MCP tools, answered by `ChatApp.handleAssistantGate`.
    static func gateSettings(token: String, port: UInt16) -> String {
        let settings: [String: Any] = ["hooks": ["PreToolUse": [[
            "matcher": "Bash|mcp__.*",
            "hooks": [["type": "http", "url": "http://127.0.0.1:\(port)\(gatePath)", "timeout": 600,
                       "headers": ["Authorization": "Bearer \(token)"]]],
        ]]]]
        let data = (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: The gate

    /// Commands that run without asking: opening things, running your Shortcuts, and looking around read-only.
    /// One simple command only; anything chained, piped, redirected or substituted asks.
    static func runsWithoutAsking(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"),
              trimmed.range(of: #"[;&|<>`]|\$\("#, options: .regularExpression) == nil else { return false }
        let words = trimmed.split(separator: " ").map(String.init)
        guard let program = words.first.map({ ($0 as NSString).lastPathComponent }) else { return false }
        switch program {
        case "open", "ls", "pwd", "date", "cal", "which", "mdfind", "sw_vers", "uptime", "whoami":
            return true
        case "shortcuts":
            return words.count >= 2 && ["list", "run", "view"].contains(words[1])
        case "defaults":
            return words.count >= 2 && words[1] == "read"
        case "pmset":
            return words.count >= 2 && words[1] == "-g"
        default:
            return false
        }
    }

    /// Connector tools that only look (Trello's `trelloReadBoard`, `trelloSearch`; Notion's `notion-fetch`,
    /// `notion-search`, `notion-get-…`, `notion-list-…`, `notion-query-…`) run without asking; anything that writes,
    /// moves or deletes asks.
    static func connectorToolOnlyReads(_ tool: String) -> Bool {
        guard tool.hasPrefix("mcp__"), let name = tool.components(separatedBy: "__").last?.lowercased() else { return false }
        let action = name.replacingOccurrences(of: #"^(notion-calendar-|notion-|trello)"#, with: "",
                                               options: .regularExpression)
        let readVerbs = ["read", "search", "fetch", "get", "list", "query", "view"]
        let writeWords = ["write", "create", "update", "delete", "move", "restore", "upload", "set", "cancel", "duplicate",
                          "convert", "link", "resolve", "complete", "send", "add", "remove", "archive", "download"]
        guard readVerbs.contains(where: { action.hasPrefix($0) }) else { return false }
        return !writeWords.contains { action.contains($0) }
    }

    /// Settings → General → Voice → "Do it runs without asking": everything runs straight away except what
    /// `isDestructive` catches.
    static let autoApproveKey = "assistant.autoApprove"

    static var autoApproves: Bool { UserDefaults.standard.bool(forKey: autoApproveKey) }

    /// What still asks with "runs without asking" on: deleting, administrator, pushing or discarding work,
    /// installing, disks (see `VoiceRouting.isRiskyCommand` and `ApprovalRequest.risk`), and connector tools that
    /// delete or remove.
    static func isDestructive(_ request: ApprovalRequest) -> Bool {
        if request.risk != nil { return true }
        if request.toolName == "Bash" { return VoiceRouting.isRiskyCommand(request.summary) }
        let action = (request.toolName.components(separatedBy: "__").last ?? "").lowercased()
        return ["delete", "remove", "archive", "trash"].contains { action.contains($0) }
    }

    /// What "Always" remembers: the exact command for Bash, the tool for MCP.
    static func alwaysKey(tool: String, summary: String) -> String {
        tool == "Bash" ? "Bash:" + summary : tool
    }

    static var alwaysAllowed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: alwaysKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: alwaysKey) }
    }

    /// The hook's answer.
    nonisolated static func gateOutput(allow: Bool, reason: String) -> [String: Any] {
        ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": allow ? "allow" : "deny",
                                "permissionDecisionReason": reason]]
    }

    // MARK: Prompt

    static let prompt = EditablePrompt(
        id: "chat.macAssistant", group: "Command bar", title: "Doing it on your Mac",
        detail: "When you ask NotchMan to do something (Do it, or speaking to the notch), this is what Claude reads.",
        placeholders: [.init("request", "what you asked"),
                       .init("app", "\"The user is in Safari.\" (empty when unknown)", required: false),
                       .init("screen", "how to see the user's screen (a screenshot already taken, or the command)",
                             required: false),
                       .init("projects", "the folder new clones go in", required: false),
                       .init("local", "the repos already on this Mac, one \"name: path\" a line", required: false)],
        defaultText: """
            You're NotchMan's assistant, acting on the user's Mac for a request typed or spoken into the notch. Do it \
            with the Bash tool: prefer `open` (apps, files, URLs), `osascript` (AppleScript for apps and System \
            Events, e.g. dark mode, volume, Music), and `shortcuts run` (the user's Shortcuts). For the user's \
            online services (Trello, Notion, Google Drive and others), use their MCP tools rather than the browser. \
            If the request is about something in the user's ChatGPT (a chat, document or answer they made there, \
            or ChatGPT's memory of them), don't search for it: reply with exactly HANDOFF_CHATGPT and nothing else. \
            Commands and changes may need the user's approval; if one is \
            denied, don't retry it another way. You can't edit files. If it's a question, just answer it.
            These projects are already on this Mac (name: path); the ones the user works in most come first:
            {local}
            When they name one, work in that folder. A spoken name may be spelled as one word or misheard, so match it \
            loosely. Never clone a project that's listed. "Make a session in" a project means its folder here. Only \
            when it isn't listed, clone it with `gh repo clone owner/name {projects}/name` (`gh repo list` finds \
            theirs). "Claude Code" is often misheard as "cloud code": a session means Claude Code on \
            this Mac, never claude.ai/code in the browser, unless they say web or browser. To start one, don't run \
            `claude` yourself: get the folder ready, then end your reply with this on a line of its own, and \
            NotchMan starts it: START_SESSION {"folder":"/full/path","task":"what they want done there, or empty"}
            Your reply is read out loud, the way a person would say it. Fit the length to the request: for a fact or \
            something you did, one short sentence ("The Spurs beat the Lakers 112 to 104 on Tuesday." "Moved Deploy \
            to Doing."). To explain something or help solve a problem, give a complete answer in plain spoken \
            sentences, step by step, as long as it needs and no longer (usually three to eight sentences), with the \
            actual working, not a vague summary. Never describe how you found it, what you searched, or what you \
            didn't find. Ask a question only if you can't go on without one. No Markdown, lists or code blocks, no \
            em dashes. Spoken requests can be misheard, so read them charitably.
            {app}
            {screen}

            Request: {request}
            """)
}

extension MacAssistant {
    /// `claude -p` doesn't wait for your claude.ai connectors (Trello, Notion, …) by default: it starts the request
    /// while they're still connecting (or before it has even fetched the list), so a request often ran without
    /// them, at random. Measured: without this, Trello was "pending" with no tools; with it, connected with all 15,
    /// every time, for about 0.9 s more at startup.
    static let environment = ["MCP_CONNECTION_NONBLOCKING": "false", "PATH": searchPath()]

    /// An app opened from the Finder or at login only gets the system's PATH, so `gh` and anything else from Homebrew
    /// came back "command not found". The usual install folders, added after what's already there.
    static func searchPath(_ current: String? = ProcessInfo.processInfo.environment["PATH"],
                           home: String = NSHomeDirectory()) -> String {
        var folders = (current ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for folder in ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"] where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }

    /// Claude Code's MCP health check (`claude mcp list`): connecting to each server refreshes your claude.ai
    /// connectors, so the next run has them. Gives up after a minute.
    static func reconnectConnectors(claude path: String) async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["mcp", "list"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let finished = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in finished.continuation.finish() }
        guard (try? process.run()) != nil else { return }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(60))
            if process.isRunning { process.terminate() }
        }
        for await _ in finished.stream {}
        timeout.cancel()
    }
}

extension ChatApp {
    /// Runs "Do it" for `request`, passing Claude's reply to `progress` as it streams in. Cancelling stops it.
    func doIt(_ request: String, retried: Bool = false,
              progress: @escaping @MainActor (String) -> Void) async throws -> String {
        guard let path = await agentMonitor.claudePath() else { throw Shell.ShellError.failed("Claude Code (claude) wasn't found.") }
        let front = IntentContext.current().frontmostApp
        let session = macAssistant.session()
        if !session.resumes { macAssistant.wantsSession = false }
        if AssistantSession.asked(in: request) { macAssistant.wantsSession = true }
        let screen: String
        if ScreenLook.mentionsScreen(request), let shot = await ScreenLook.capture() {
            progress("Looking at your screen")
            screen = "A screenshot of the user's screen, taken just now, is at \(shot.path). Read it first: the request "
                + "is about what's on it."
        } else {
            try? FileManager.default.createDirectory(at: ScreenLook.folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let file = ScreenLook.folder.appending(path: "screen.png").path
            screen = "If you need to see the user's screen, run `screencapture "
                + "\(ScreenLook.command(display: ScreenLook.cursorDisplayNumber(), to: URL(fileURLWithPath: file)).joined(separator: " "))` "
                + "then Read \(file). Don't ask the user to read or paste what's on their screen."
        }
        let folders = agentMonitor.agents.map { ClaudeAgentsMonitor.projectFolder($0.cwd) } + agentMonitor.startedFolders
        let local = await Task.detached(priority: .userInitiated) { LocalProject.find(sessions: folders) }.value
        // A follow-up ("yes, clone it") still counts what you asked before it.
        macAssistant.request = session.resumes ? macAssistant.request + " " + request : request
        macAssistant.projects = local
        let arguments = MacAssistant.arguments(request: request, frontmostApp: front, session: session,
                                               model: MacAssistant.model, token: HookServer.shared.token, screen: screen,
                                               projects: AssistantSession.projectsFolder(agentMonitor.recentFolders),
                                               local: local)
        defer {
            clearAssistantWaits()
            ScreenLook.clean()
        }
        do {
            // While it works, `progress` gets one short line about what it's doing ("Opening trello.com"), not its
            // running commentary; the answer is only the final reply.
            progress(MacAssistant.StatusReader.starting)
            let unavailable = ClaudeProcess.Locked<[String]>([])
            let answer = try await ClaudeProcess.stream(path, arguments, timeout: 600,
                                                        environment: MacAssistant.environment,
                                                        reader: MacAssistant.StatusReader.self) { status in
                let step = ToolStep.decode(status)
                if step.isUnavailableConnector {
                    unavailable.update { $0 += step.title.components(separatedBy: "\n") }
                    return
                }
                // The line that asks for a session isn't part of what it says.
                let shown = step.isReply ? ToolStep.reply(AssistantSession.visible(step.title)).encoded : status
                Task { @MainActor in progress(shown) }
            }
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            // A connector it needed (Trello, …) didn't connect this time. Claude Code's health check reconnects them
            // (what /mcp or `claude mcp list` in a terminal did by hand): run it, then try once more, fresh.
            let missed = unavailable.update { $0 }.filter {
                request.localizedCaseInsensitiveContains($0) || trimmed.localizedCaseInsensitiveContains($0)
            }
            if !retried, !missed.isEmpty {
                progress(ToolStep(title: "Reconnecting \(missed.joined(separator: ", "))", index: 0).encoded)
                await MacAssistant.reconnectConnectors(claude: path)
                macAssistant.forget()
                return try await doIt(request, retried: true, progress: progress)
            }
            // It's ChatGPT's to answer: open the conversation, or ask there.
            if trimmed.contains(MacAssistant.handOffMarker) { return handToChatGPT(request) }
            let said = AssistantSession.visible(trimmed)
            if macAssistant.wantsSession, let session = AssistantSession.requested(in: trimmed) {
                macAssistant.wantsSession = false
                return await startSession(session, reply: said)
            }
            return said.isEmpty ? "Done." : said
        } catch {
            // A conversation that failed to resume (expired, deleted) starts fresh next time.
            if session.resumes { macAssistant.forget() }
            throw error
        }
    }

    /// The PreToolUse hook for "Do it": harmless commands and ones you said Always to pass; the rest wait in the bar.
    func handleAssistantGate(_ body: Data) async -> HookServer.Response {
        guard let request = ApprovalRequest.decode(body) else { return .empty }
        guard request.sessionID == macAssistant.sessionID else {
            return .json(MacAssistant.gateOutput(allow: false, reason: "Not a NotchMan request."))
        }
        if request.toolName == "Bash",
           let here = LocalProject.alreadyHere(request.summary, request: macAssistant.request, projects: macAssistant.projects) {
            return .json(MacAssistant.gateOutput(allow: false, reason: "\(here.name) is already on this Mac, at \(here.path). "
                + "Use that folder; don't clone it anywhere."))
        }
        let key = MacAssistant.alwaysKey(tool: request.toolName, summary: request.summary)
        if (request.toolName == "Bash" && (MacAssistant.runsWithoutAsking(request.summary)
                                           || ScreenLook.isScreenshot(request.summary)))
            || MacAssistant.connectorToolOnlyReads(request.toolName)
            || MacAssistant.alwaysAllowed.contains(key)
            || (MacAssistant.autoApproves && !MacAssistant.isDestructive(request)) {
            return .json(MacAssistant.gateOutput(allow: true, reason: "Allowed by NotchMan."))
        }
        var asked = request
        let label = request.toolName == "Bash" ? "“\(request.summary.prefix(40))\(request.summary.count > 40 ? "…" : "")”"
                                               : ApprovalRequest.action(for: request.toolName).lowercased()
        asked.always = AlwaysAllow(label: "Always allow \(label)", update: "{}")
        macAssistant.waitingIDs.insert(asked.id)
        let decision = await waitForDecision(on: asked, notify: false, wait: 300)
        macAssistant.waitingIDs.remove(asked.id)
        if decision == .always { MacAssistant.alwaysAllowed.insert(key) }
        let allowed = decision == .allow || decision == .always
        return .json(MacAssistant.gateOutput(allow: allowed, reason: allowed ? "Allowed in NotchMan." : "The user denied this."))
    }

    /// The run ended (or was stopped): nothing it asked about is waiting any more.
    private func clearAssistantWaits() {
        for id in macAssistant.waitingIDs { resolveApproval(id, .deny) }
        macAssistant.waitingIDs.removeAll()
    }
}
