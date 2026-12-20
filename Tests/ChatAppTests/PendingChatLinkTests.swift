import Foundation
import Testing
@testable import ChatApp

struct PendingChatLinkTests {
    @Test func onlyANewConversationSoonAfterThePromptIsLinked() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let link = PendingChatLink(app: "jobs", ref: "7|Fit", since: start, known: ["old-chat"])
        #expect(link.accepts(conversationID: "new-chat", at: start.addingTimeInterval(60)))
        #expect(!link.accepts(conversationID: "old-chat", at: start.addingTimeInterval(60)), "opening an old chat isn't the new one")
        #expect(!link.accepts(conversationID: "new-chat", at: start.addingTimeInterval(PendingChatLink.window + 1)))
    }
}
