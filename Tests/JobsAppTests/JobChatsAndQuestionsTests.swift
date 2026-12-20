import Foundation
import Testing
@testable import JobsApp

@MainActor
struct JobChatsAndQuestionsTests {
    // MARK: Chats linked to a job

    @Test func jobsCarryTheirLinkedChats() throws {
        let json = """
        [{"id": 7, "company": "Acme", "title": "SWE Intern", "url": null, "created_at": "2026-10-01T10:00:00.000Z",
          "latest_event": null, "pending_after": null,
          "chats": [{"id": 1, "url": "https://chatgpt.com/c/abc12345", "title": "Fit"},
                    {"id": 2, "url": "https://claude.ai/chat/0b8a9e2e-0000-4000-8000-000000000000", "title": ""}]},
         {"id": 8, "company": "Old", "title": "Server", "url": null, "created_at": "2026-10-01T10:00:00.000Z",
          "latest_event": null, "pending_after": null}]
        """
        let jobs = try JSONDecoder().decode([JobRecord].self, from: Data(json.utf8)).map(TrackedJob.init)
        #expect(jobs[0].chats.map(\.name) == ["Fit", "Claude chat"])
        #expect(jobs[0].chats.map(\.service) == ["chatgpt", "claude"])
        #expect(jobs[1].chats.isEmpty, "older JobManager sends no chats")
    }

    @Test func chatRefRoundTrips() {
        let ref = JobsApp.chatRef(jobID: 42, name: "Fit | tailoring")
        #expect(JobsApp.parseChatRef(ref)?.jobID == 42)
        #expect(JobsApp.parseChatRef(ref)?.name == "Fit | tailoring")
        #expect(JobsApp.parseChatRef("nope|x") == nil)
    }

    // MARK: Questions the drafts missed

    @Test func otherTextFieldsCanBeAdded() {
        let plans = [
            FieldPlan(key: "why", label: "Why us?", kind: "textarea", required: true, status: "unknown", note: nil, category: "narrative"),
            FieldPlan(key: "extra", label: "Anything else?", kind: "textarea", required: false, status: "skipped", note: nil, category: "narrative"),
            FieldPlan(key: "proud", label: "A project you're proud of", kind: "text", required: false, status: "unknown", note: nil, category: "fact"),
            FieldPlan(key: "name", label: "First name", kind: "text", required: true, status: "resolved", note: nil, category: "fact"),
            FieldPlan(key: "agree", label: "I certify", kind: "checkbox", required: true, status: "unknown", note: nil, category: "attestation"),
        ]
        let report = AutofillReport.from(plans: plans, results: [])
        #expect(report.draftable.map(\.key) == ["why"])
        #expect(report.addable.map(\.key) == ["extra", "proud"], "filled one-line boxes and non-text fields aren't offered")
    }

    @Test func addedQuestionsComeBackOnTheNextAutofill() {
        let found = [DraftItem(key: "why", label: "Why us?", required: true)]
        let addable = [DraftItem(key: "extra", label: "Anything else?", required: false)]
        let restored = JobsApp.restoredQuestions(["Anything else?", "Why us?", "Describe a hard bug", "Anything else?"],
                                                 found: found, addable: addable)
        #expect(restored.map(\.key) == ["extra", DraftItem.typedPrefix + "Describe a hard bug"])
        #expect(restored.map(\.added) == [true, true])
        #expect(restored.map(\.isTyped) == [false, true], "a typed question has no field: Copy, not Insert")
    }
}
