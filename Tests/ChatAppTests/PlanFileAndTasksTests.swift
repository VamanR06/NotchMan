import Foundation
import Testing
@testable import ChatApp

/// Claude Code 2.1.330 keeps a plan in `~/.claude/plans/<name>.md` and calls ExitPlanMode with no input; tasks come
/// from TaskCreate / TaskUpdate as Claude works (shapes copied from real session files).
@Suite struct PlanFileAndTasksTests {
    private func parser(_ lines: [String]) -> TranscriptParser {
        var parser = TranscriptParser()
        parser.feed(Data((lines.joined(separator: "\n") + "\n").utf8))
        return parser
    }

    @Test func approvingAPlanReadsItsStepsFromThePlanFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "plans-\(UUID().uuidString)/.claude/plans")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "hello.md").path
        try "# Plan: hello\n\n## Steps\n\n1. Create hello.txt\n2. Check it\n".write(toFile: file, atomically: true, encoding: .utf8)
        let parsed = parser([
            #"{"type":"attachment","uuid":"m1","isSidechain":false,"attachment":{"type":"plan_mode","reminderType":"full","planFilePath":"\#(file)"}}"#,
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"plan hello"}}"#,
            #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"w1","name":"Write","input":{"file_path":"\#(file)","content":"x"}}]}}"#,
            #"{"type":"assistant","uuid":"a2","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"p1","name":"ExitPlanMode","input":{}}]}}"#,
            #"{"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"p1","content":"User has approved your plan. You can now start coding."}]}}"#,
        ])
        #expect(parsed.planFile == file)
        #expect(parsed.todosFromPlan)
        #expect(parsed.todos.map(\.title) == ["Create hello.txt", "Check it"])
    }

    @Test func tasksFollowClaudesUpdatesMidTurn() {
        var lines = [#"{"type":"user","uuid":"u1","message":{"role":"user","content":"fix it"}}"#]
        func create(_ id: String, _ subject: String, number: Int) {
            lines.append(#"{"type":"assistant","uuid":"c\#(id)","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"\#(id)","name":"TaskCreate","input":{"subject":"\#(subject)","description":"d"}}]}}"#)
            lines.append(#"{"type":"user","uuid":"r\#(id)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"Task #\#(number) created successfully: \#(subject)"}]}}"#)
        }
        func update(_ id: String, task: Int, _ status: String) {
            lines.append(#"{"type":"assistant","uuid":"u\#(id)","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"\#(id)","name":"TaskUpdate","input":{"taskId":"\#(task)","status":"\#(status)"}}]}}"#)
        }
        create("t1", "One", number: 1)
        create("t2", "Two", number: 2)
        update("x1", task: 1, "in_progress")
        var parsed = parser(lines)
        #expect(parsed.todos.map(\.status) == [.inProgress, .pending])
        // A message sent mid-turn doesn't clear the list; Claude adds a task for it and finishes the first.
        lines.append(#"{"type":"attachment","uuid":"q1","isSidechain":false,"attachment":{"type":"queued_command","prompt":"also this","commandMode":"prompt","origin":{"kind":"human"}}}"#)
        update("x2", task: 1, "completed")
        create("t3", "Three", number: 3)
        parsed = parser(lines)
        #expect(parsed.todos.map(\.title) == ["One", "Two", "Three"])
        #expect(parsed.todos.map(\.status) == [.completed, .pending, .pending])
    }
}
