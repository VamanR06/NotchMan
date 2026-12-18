import Foundation
import Testing
@testable import ChatApp

@MainActor @Suite struct ChatHandOffTests {
    private func thread(_ title: String, _ service: ChatService = .chatgpt, daysAgo: Double = 1) -> ChatThread {
        ChatThread(service: service, conversationID: UUID().uuidString, url: "https://chatgpt.com/c/\(UUID().uuidString)",
                   title: title, project: nil, updated: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    @Test func findsTheConversationYouMean() {
        let threads = [thread("Weekend plans"), thread("Résumé for SWE internship", daysAgo: 3),
                       thread("Resume bullet points", daysAgo: 9), thread("Résumé review", .claude, daysAgo: 0.5)]
        #expect(ChatApp.matchingChat("find the resume I made on chat", in: threads)?.title == "Résumé for SWE internship",
                "newest ChatGPT match, accents ignored")
        #expect(ChatApp.matchingChat("open my resume bullet points from chatgpt", in: threads)?.title == "Resume bullet points")
        #expect(ChatApp.matchingChat("find the resumes I made", in: threads) != nil, "plural still matches")
        #expect(ChatApp.matchingChat("find my cover letter on chat", in: threads) == nil, "nothing named that")
        #expect(ChatApp.matchingChat("find the thing I made on chat", in: threads) == nil)
        #expect(ChatApp.matchingChat("what did I make on chat", in: threads) == nil, "no words that name one")
    }
}
