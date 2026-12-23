import Foundation

/// A prompt another app started a new chat with, waiting for that chat's link (it gets one once you send it) to
/// report back: e.g. Jobs links the ChatGPT chat about a job's fit to the job.
struct PendingChatLink: Equatable {
    /// How long after the prompt a new conversation still counts as its chat.
    static let window: TimeInterval = 3 * 3600

    let app: String
    let ref: String
    let since: Date
    /// Conversations already known when the prompt went in: opening one of those isn't the new chat.
    let known: Set<String>

    func accepts(conversationID: String, at now: Date = Date()) -> Bool {
        now.timeIntervalSince(since) < Self.window && !known.contains(conversationID)
    }
}
