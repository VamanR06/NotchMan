import Foundation
import NotchKit

/// Handing a request to ChatGPT: something you made or talked about there ("find the resume I made on chat") opens
/// that conversation, found by its title in the Chats list; anything else is asked in a new chat (in your default
/// ChatGPT project, if you set one), where ChatGPT's memory and connectors can answer it.
extension ChatApp {
    /// Words that don't say which conversation you mean.
    static let chatSearchStopWords: Set<String> = [
        "find", "open", "show", "pull", "up", "get", "bring", "look", "for", "search", "the", "a", "an", "my", "me",
        "i", "made", "make", "created", "wrote", "had", "did", "was", "were", "that", "this", "it", "on", "in", "from",
        "with", "about", "of", "to", "and", "chat", "chats", "chatgpt", "gpt", "conversation", "thread", "where",
        "which", "we", "you", "your", "can", "could", "please", "hey", "earlier", "yesterday", "last", "week", "again",
    ]

    /// The ChatGPT (then Claude) conversation whose title has every meaningful word of `request`, newest first.
    static func matchingChat(_ request: String, in threads: [ChatThread]) -> ChatThread? {
        let fold = { (text: String) in text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let words = fold(request).split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 3 && !chatSearchStopWords.contains($0) }
            // "resumes" finds "Resume …"
            .map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
        guard !words.isEmpty else { return nil }
        let matches = threads.filter { thread in
            let title = fold(thread.title)
            return words.allSatisfy { title.contains($0) }
        }
        return matches.sorted {
            ($0.service == .chatgpt ? 0 : 1, -($0.updated ?? .distantPast).timeIntervalSince1970)
                < ($1.service == .chatgpt ? 0 : 1, -($1.updated ?? .distantPast).timeIntervalSince1970)
        }.first
    }

    /// Opens the conversation `request` is about, or asks ChatGPT in a new chat. Returns what happened, in a line.
    @discardableResult
    func handToChatGPT(_ request: String, continuing: Bool = false) -> String {
        let speaks = NotchSpeech.shared.speakNextChatReply || NotchSpeech.shared.voiceTaskRunning
        if !continuing, let thread = Self.matchingChat(request, in: chatThreads) {
            open(thread)
            context?.send(NotchMessage(name: Self.revealMessage), to: id, reveal: true)
            return "Opened “\(thread.title)” in \(thread.service.shortName)."
        }
        NotchSpeech.shared.speakNextChatReply = speaks
        AskAI.shared.send(request, service: ChatService.chatgpt.rawValue,
                          url: continuing ? nil : defaultProjects[.chatgpt], submit: true, here: continuing)
        NotchSpeech.shared.speakNextChatReply = false
        return continuing ? "Sent to ChatGPT." : "Asked ChatGPT."
    }

    /// Brings the Chat app forward (no other effect).
    static let revealMessage = "chat.reveal"
}
