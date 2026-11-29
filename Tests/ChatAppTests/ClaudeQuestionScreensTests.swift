@testable import ChatApp
import Foundation
import Testing

/// AskUserQuestion with several questions, a multiple-choice one, the review of the answers, and the plan approval,
/// as a real Claude Code 2.1.330 draws them (captured from a live run).
@MainActor @Suite struct ClaudeQuestionScreensTests {
    private let rule = String(repeating: "─", count: 80)

    private var colorTab: [String] {
        [rule,
         "←  ☐ Color  ☐ Sizes  ✔ Submit  →",
         "",
         "Which color?",
         "",
         "❯ 1. Red",
         "     Choose red",
         "  2. Green",
         "     Choose green",
         "  3. Blue",
         "     Choose blue",
         "  4. Type something.",
         rule,
         "  5. Chat about this",
         "",
         "Enter to select · Tab/Arrow keys to navigate · Esc to cancel"]
    }

    private func sizesTab(selected: Int?) -> [String] {
        func mark(_ row: Int) -> String { row == selected ? "❯" : " " }
        return [rule,
                "←  ☐ Color  ☒ Sizes  ✔ Submit  →",
                "",
                "Which sizes?",
                "",
                "\(mark(1)) 1. [ ] Small",
                "         Choose small",
                "\(mark(2)) 2. [ ] Medium",
                "         Choose medium",
                "\(mark(3)) 3. [✔] Large",
                "         Choose large",
                "\(mark(4)) 4. [ ] Type something",
                selected == 5 ? "❯    Submit" : "     Submit",
                rule,
                "\(mark(6)) 5. Chat about this",
                "",
                "Enter to select · Tab/Arrow keys to navigate · Esc to cancel"]
    }

    private let review = [
        String(repeating: "─", count: 80),
        "←  ☒ Color  ☒ Sizes  ✔ Submit  →",
        "",
        "Review your answers",
        "",
        " ● Which color?",
        "   → Green",
        " ● Which sizes?",
        "   → Small, Medium",
        "",
        "❯ 1. Submit answers",
        "  2. Cancel",
        "", "", "",
    ]

    private let plan = [
        "  ⎿  /plan to preview",
        String(repeating: "▔", count: 80),
        "  " + String(repeating: "─", count: 80),
        "   Ready to code?",
        "",
        "   Here is Claude's plan:",
        "  " + String(repeating: "╌", count: 80),
        "   Plan: Create hello.txt containing \"hi\"",
        "",
        "   1. Create hello.txt with the content hi.",
        "  " + String(repeating: "╌", count: 80),
        "  " + String(repeating: "─", count: 80),
        "   Claude has written up a plan and is ready to execute. Would you like to proceed?",
        "",
        "   ❯ 1. Yes, and use auto mode",
        "     2. Yes, manually approve edits",
        "     3. Tell Claude what to change",
        "        shift+tab to approve with this feedback",
        "",
        "   ctrl+g to edit in VS Code · ",
        "   ~/.claude/plans/hello-plan.md",
    ]

    @Test func severalQuestionsShowAsTabsNotATitle() throws {
        let prompt = try #require(ClaudePrompt.parse(colorTab))
        #expect(prompt.title == ["Which color?"])
        #expect(prompt.tabs == [.init(label: "Color", answered: false), .init(label: "Sizes", answered: false)])
        #expect(prompt.options.map(\.label) == ["Red", "Green", "Blue", "Type something.", "Chat about this"])
        #expect(prompt.options.allSatisfy { $0.checked == nil })
        #expect(!prompt.isPlanApproval)
    }

    @Test func multipleChoiceHasBoxesAndASubmitRow() throws {
        let prompt = try #require(ClaudePrompt.parse(sizesTab(selected: 1)))
        #expect(prompt.options.map(\.label) == ["Small", "Medium", "Large", "Type something", "Submit", "Chat about this"])
        #expect(prompt.options.map(\.checked) == [false, false, true, false, nil, nil])
        #expect(prompt.options[0].detail == "Choose small")
        #expect(prompt.options[3].isTextEntry)
        #expect(prompt.options[3].detail == nil, "Submit is a row of its own, not option 4's description")
        #expect(prompt.tabs.map(\.answered) == [false, true])
        // Its number toggles a box; Submit is reached with the arrows.
        #expect(prompt.keys(for: prompt.options[2]) == Array("3".utf8))
        #expect(prompt.keys(for: prompt.options[4]) == Array(repeating: ClaudeKey.down, count: 4).flatMap { $0 } + [0x0D])
    }

    @Test func theSubmitRowCanBeTheHighlightedOne() throws {
        let prompt = try #require(ClaudePrompt.parse(sizesTab(selected: 5)))
        #expect(prompt.options.first(where: \.isSelected)?.label == "Submit")
    }

    @Test func theReviewOfSeveralAnswersHasNoFooterButIsStillAPrompt() throws {
        let prompt = try #require(ClaudePrompt.parse(review))
        #expect(prompt.options.map(\.label) == ["Submit answers", "Cancel"])
        #expect(prompt.title.first == "Review your answers")
        #expect(prompt.title.contains("→ Green"))
    }

    @Test func thePlanApprovalIsAPromptWithItsFile() throws {
        let prompt = try #require(ClaudePrompt.parse(plan))
        #expect(prompt.isPlanApproval)
        #expect(prompt.options.map(\.label) == ["Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change"])
        #expect(prompt.options[2].isTextEntry)
        #expect(prompt.title == ["Claude has written up a plan and is ready to execute. Would you like to proceed?"])
        #expect(prompt.planPath == NSString(string: "~/.claude/plans/hello-plan.md").expandingTildeInPath)
        #expect(prompt.extraKeys.isEmpty, "no ctrl+g button: the plan shows beside the session")
    }

    @Test func claudesInputBoxAfterAnsweringIsntAPrompt() {
        let after = ["⏺ Answered Claude's questions:", "  ⎿  · Which color? → Green", rule, "❯ ", rule,
                     "  ⏸ manual mode on · ? for shortcuts · ← 1 agent"]
        #expect(ClaudePrompt.parse(after) == nil)
    }

    @Test func aWorkingJobThatsIdleHasFinishedItsTurn() {
        func agent(_ state: String?, _ status: String?, kind: ClaudeAgent.Kind = .background) -> ClaudeAgent {
            ClaudeAgent(id: "a", shortID: "a", name: "a", cwd: "/tmp", kind: kind, state: state, status: status, startedAt: nil)
        }
        #expect(agent("working", "busy").phase == .working)
        #expect(agent("working", "idle").phase == .done)
        #expect(agent("working", nil).phase == .working)
        var ended = agent("working", "busy")
        ended.turnEnded = true
        #expect(ended.phase == .done)
        #expect(agent(nil, "busy", kind: .interactive).phase == .working)
    }

    @Test func theSessionFileSaysWhenATurnIsOver() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "turnstate-\(UUID().uuidString)/proj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "s1.jsonl")
        let prompt = #"{"type":"user","uuid":"u1","message":{"role":"user","content":"hi"}}"#
        let done = #"{"type":"system","subtype":"turn_duration","uuid":"d1"}"#
        try (prompt + "\n").write(to: file, atomically: true, encoding: .utf8)
        let projects = folder.deletingLastPathComponent()
        #expect(!TurnState.ended(sessionID: "s1", directory: projects))
        try (prompt + "\n" + done + "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(TurnState.ended(sessionID: "s1", directory: projects))
        #expect(!TurnState.ended(sessionID: "missing", directory: projects))
    }
}
