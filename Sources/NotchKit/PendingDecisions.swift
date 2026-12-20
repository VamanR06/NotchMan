import Foundation

/// Something waiting on a yes or no from you (a Claude Code tool call), as the command bar and voice see it.
/// The Agents app publishes these; the bar shows the ones its own "Do it" runner asked for, and a spoken "yes" or
/// "no" answers them.
public struct PendingDecision: Identifiable {
    public enum Answer: Sendable { case allow, always, deny }

    public let id: String
    /// "Run command", "Edit file".
    public var action: String
    /// The command, file or URL.
    public var summary: String
    public var project: String
    /// Why it deserves a second look; a bare spoken "yes" never allows one of these.
    public var risk: String?
    /// "Always allow “…”", when there's one.
    public var alwaysLabel: String?
    /// Asked by the command bar's "Do it" runner (shown in the bar's answer).
    public var fromCommandBar: Bool
    public var resolve: @MainActor (Answer) -> Void

    public init(id: String, action: String, summary: String, project: String, risk: String? = nil,
                alwaysLabel: String? = nil, fromCommandBar: Bool = false,
                resolve: @escaping @MainActor (Answer) -> Void) {
        self.id = id
        self.action = action
        self.summary = summary
        self.project = project
        self.risk = risk
        self.alwaysLabel = alwaysLabel
        self.fromCommandBar = fromCommandBar
        self.resolve = resolve
    }
}

@MainActor @Observable
public final class PendingDecisions {
    public static let shared = PendingDecisions()
    public private(set) var items: [PendingDecision] = []

    public init() {}

    public func publish(_ items: [PendingDecision]) {
        self.items = items
    }

    public var forCommandBar: [PendingDecision] { items.filter(\.fromCommandBar) }
}

/// Speaking a reply out loud, from anywhere (the engine sets `speak` to its synthesizer when spoken replies are on).
@MainActor
public final class NotchSpeech {
    public static let shared = NotchSpeech()
    /// Says `text` (already shortened); nil when spoken replies are off.
    public var speak: ((String) -> Void)?
    /// The next chat sent in a ChatGPT or Claude tab came from your voice: read its reply out when it lands.
    public var speakNextChatReply = false
    /// A spoken request is running (a chat it starts has its reply read out too).
    public var voiceTaskRunning = false
    /// A reply read out from a chat tab asked you something: listen for the answer (the service's id).
    public var onChatFollowUp: ((String) -> Void)?
    public init() {}

    /// Starts reading out a reply that's still arriving; `add` each sentence as it's complete. Nil when off.
    public var begin: (() -> Void)?
    public var add: ((String) -> Void)?

    public func beginReply() { begin?() }

    /// One finished sentence of a reply being read out as it arrives (Markdown and code left out).
    public func say(sentence: String) {
        let spoken = SpokenText.summary(sentence, sentences: 1)
        guard !spoken.isEmpty else { return }
        add?(spoken)
    }

    /// Speaks the first sentences of `reply`, if spoken replies are on.
    public func say(reply: String) {
        let summary = SpokenText.summary(reply)
        guard !summary.isEmpty else { return }
        speak?(summary)
    }
}
