import Foundation

/// A Claude Code session as voice sees it.
public struct SpokenSession: Equatable, Identifiable, Sendable {
    public enum Phase: Sendable { case needsYou, working, idle }

    public let id: String
    public var name: String
    public var project: String
    public var phase: Phase
    /// It runs in the background, so NotchMan can type to it. One in a terminal window of yours can't be reached.
    public var canTalk: Bool

    public init(id: String, name: String, project: String, phase: Phase, canTalk: Bool = true) {
        self.id = id
        self.name = name
        self.project = project
        self.phase = phase
        self.canTalk = canTalk
    }

    /// What to call it out loud: its name, or its project when the name is a whole sentence.
    public var spoken: String { name.split(separator: " ").count > 5 || name.isEmpty ? project : name }
}

/// News about a session you aren't looking at, to be said out loud.
public struct SpokenUpdate {
    /// `reply`: the answer to something you said to it, that you didn't stay for.
    public enum Kind: Sendable { case stuck, asks, reply, done }

    public var kind: Kind
    public var sessionID: String
    /// "bus-tracker".
    public var who: String
    /// The whole sentence, when it's the only one of its kind ("bus-tracker wants to run a command.").
    public var line: String
    /// Still worth saying: a request you've answered meanwhile isn't.
    public var isCurrent: @MainActor () -> Bool

    public init(kind: Kind, sessionID: String, who: String, line: String,
                isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.kind = kind
        self.sessionID = sessionID
        self.who = who
        self.line = line
        self.isCurrent = isCurrent
    }
}

/// Your Claude Code sessions, for voice: the Agents app fills these in, the engine's voice session uses them.
@MainActor
public final class SpokenSessions {
    public static let shared = SpokenSessions()
    /// Settings → General → Voice → "Say when a session needs you".
    public static let updatesKey = "voice.agentUpdates"

    /// The sessions there are, the ones that matter most first.
    public var list: () -> [SpokenSession] = { [] }
    /// Types `text` into a session and returns its reply once the turn is over.
    public var ask: @MainActor (_ id: String, _ text: String) async throws -> String = { _, _ in "" }
    /// Interrupts the turn it's on (as Esc does); the session stays open.
    public var interrupt: @MainActor (_ id: String) async throws -> Void = { _ in }
    /// Something happened in a session (set by the engine, which waits for a quiet moment to say it).
    public var announce: (SpokenUpdate) -> Void = { _ in }

    public init() {}

    public static var saysUpdates: Bool { UserDefaults.standard.object(forKey: updatesKey) as? Bool ?? true }
}

/// Talking to your sessions by voice. Rules only: "switch to bus tracker" (then everything you say goes there until
/// "go back"), "stop bus tracker".
public enum SessionRouting {
    public enum Command: Equatable {
        /// Everything you say goes to this session from now on.
        case focus(SpokenSession)
        /// Back to Do it and the rest.
        case home
        case stop(SpokenSession)
        /// Said to the session you switched to.
        case tell(SpokenSession, String)
        case message(String)
    }

    static let focusVerbs = ["switch over to", "switch to", "go to", "talk to", "focus on"]
    static let stopVerbs = ["stop", "interrupt", "cancel"]
    static let homeWords: Set<String> = ["go back", "back", "go home", "home", "switch back", "back to you", "back to notchman",
                                         "that's all for now", "stop talking to it", "never mind", "nevermind"]

    /// What `transcript` does with your sessions, or nil when it's for the usual rules. `focused`: the session you
    /// switched to. `answersPending`: a request is waiting, so "yes" is its answer. `isApp`: an app by that name exists.
    public static func route(_ transcript: String, sessions: [SpokenSession], focused: SpokenSession? = nil,
                             answersPending: Bool = false, wakeName: String = WakeWord.name,
                             isApp: (String) -> Bool = { _ in false }) -> Command? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = VoiceRouting.normalized(text)
        guard !spoken.isEmpty else { return nil }

        if focused != nil, homeWords.contains(spoken) || spoken == "back to " + VoiceRouting.normalized(wakeName) {
            return .home
        }
        if let focused, !answersPending, stopVerbs.contains(spoken) {
            return focused.phase == .idle ? .message("\(focused.spoken) isn't working on anything.") : .stop(focused)
        }
        // An app's own name wins over a session that only sounds like it ("switch to Slack").
        if let name = after(focusVerbs, in: spoken),
           let session = best(find(name, in: sessions, exactly: isApp(name))) {
            return session.canTalk ? .focus(session) : .message(unreachable(session))
        }
        if let name = after(stopVerbs, in: spoken) {
            let found = focused.map { ["it", "that", "this"].contains(name) ? [$0] : [] } ?? []
            let matches = found.isEmpty ? find(name, in: sessions) : found
            let working = matches.filter { $0.phase != .idle }
            if working.count > 1 {
                return .message("\(working.count) sessions there are working. Say the session's name.")
            }
            if let session = working.first {
                return session.canTalk ? .stop(session) : .message(unreachable(session))
            }
            if let idle = matches.first { return .message("\(idle.spoken) isn't working on anything.") }
        }
        guard let focused else { return nil }
        // Still yours to use while you're talking to a session: answering a request, naming who it's for ("hey chat"),
        // opening an app.
        if answersPending, VoiceRouting.answer(in: spoken) != nil { return nil }
        if VoiceRouting.prefixes.contains(where: { spoken == $0.0 || spoken.hasPrefix($0.0 + " ") }) { return nil }
        if let (app, _) = VoiceRouting.appRequest(spoken), isApp(app) { return nil }
        return .tell(focused, text)
    }

    /// Of the sessions a name fits: one NotchMan can type to, if there is one.
    private static func best(_ found: [SpokenSession]) -> SpokenSession? {
        found.first(where: \.canTalk) ?? found.first
    }

    private static func unreachable(_ session: SpokenSession) -> String {
        "\(session.spoken) is running in a terminal window, so I can't reach it from here."
    }

    private static func after(_ verbs: [String], in spoken: String) -> String? {
        verbs.first { spoken.hasPrefix($0 + " ") }.map { String(spoken.dropFirst($0.count + 1)) }
    }

    /// The sessions `spoken` names, by their name or project: the same letters ("bus tracker" is bus-tracker), else
    /// the start of just one name, else a near miss. In the order given.
    static func find(_ spoken: String, in sessions: [SpokenSession], exactly: Bool = false) -> [SpokenSession] {
        var words = spoken.split(separator: " ").map(String.init)
        while let first = words.first, ["the", "my", "session", "agent"].contains(first) { words.removeFirst() }
        while let last = words.last, ["session", "agent", "project", "please"].contains(last) { words.removeLast() }
        let key = VocabularyFix.letters(words.joined())
        guard key.count >= 2 else { return [] }
        let keyed = sessions.map { ($0, [$0.name, $0.project].map(VocabularyFix.letters)) }
        let exact = keyed.filter { $0.1.contains(key) }.map(\.0)
        if !exact.isEmpty || exactly || key.count < 4 { return exact }
        let started = Set(keyed.flatMap(\.1).filter { $0.hasPrefix(key) })
        if started.count == 1 { return keyed.filter { $0.1.contains(started.first!) }.map(\.0) }
        return keyed.filter { $0.1.contains { !$0.isEmpty && VocabularyFix.distance(key, $0) * 5 <= $0.count } }.map(\.0)
    }
}
