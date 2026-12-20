import Foundation

/// One thing a task did ("Reading Trello", with the call behind it), passed through a progress callback as a
/// single string so the callers that only show a status line keep working: they show `title`.
public struct ToolStep: Equatable, Sendable {
    /// What it's doing, in words ("Opening trello.com").
    public var title: String
    /// The call itself: a command, a URL, a connector call with its arguments.
    public var detail: String?
    /// Counts the steps, so a second identical call is still a new step.
    public var index: Int

    public init(title: String, detail: String? = nil, index: Int = 0) {
        self.title = title
        self.detail = detail
        self.index = index
    }

    private static let separator: Character = "\u{1F}"

    /// The progress string for this step.
    public var encoded: String {
        [title, detail ?? "", String(index)].joined(separator: String(Self.separator))
    }

    /// A progress string read back: a step, or plain text (an older producer, a "Thinking").
    public static func decode(_ text: String) -> ToolStep {
        let parts = text.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return ToolStep(title: text) }
        return ToolStep(title: parts[0], detail: parts[1].isEmpty ? nil : parts[1], index: Int(parts[2]) ?? 0)
    }

    /// Just the words, for places that show one status line.
    public static func title(of text: String) -> String {
        let step = decode(text)
        return step.isReply ? "Answering" : step.title
    }

    /// Not a step: the reply so far, as it streams (its text in `title`).
    public static func reply(_ text: String) -> ToolStep { ToolStep(title: text, index: -1) }
    public var isReply: Bool { index == -1 }

    /// Not a step: a connector that didn't connect when the run started (its name, "Trello", in `title`).
    public static func unavailable(_ connector: String) -> ToolStep { ToolStep(title: connector, index: -2) }
    public var isUnavailableConnector: Bool { index == -2 }
}
