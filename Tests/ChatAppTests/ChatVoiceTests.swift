import Foundation
import Testing
@testable import ChatApp
@testable import NotchKit

@MainActor @Suite struct ChatVoiceTests {
    private func line(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)
    }
    private func user(_ text: String) -> Data {
        line(["type": "user", "uuid": UUID().uuidString, "message": ["role": "user", "content": text]])
    }
    private func claude(_ text: String, stop: String = "end_turn") -> Data {
        line(["type": "assistant", "uuid": UUID().uuidString,
              "message": ["role": "assistant", "stop_reason": stop, "content": [["type": "text", "text": text]]]])
    }

    @Test func theAnswerIsTheLastReplyOfTheTurn() {
        var awaited = AwaitedReply(to: "run the tests")
        #expect(awaited.feed(user("run the tests")) == nil)
        #expect(awaited.feed(claude("Running them.", stop: "tool_use")) == nil)
        #expect(awaited.feed(claude("All pass.")) == .replied("All pass."))
    }

    @Test func anEarlierTurnEndingIsntTheAnswer() {
        var awaited = AwaitedReply(to: "now add tests")
        #expect(awaited.feed(claude("The page is fixed.")) == nil)
        #expect(awaited.feed(user("Now add tests")) == nil)
        #expect(awaited.feed(claude("Added three.")) == .replied("Added three."))
    }

    @Test func aMessageTakenInMidTurn() {
        var awaited = AwaitedReply(to: "use tabs")
        #expect(awaited.feed(claude("Editing.", stop: "tool_use")) == nil)
        #expect(awaited.feed(line(["type": "attachment", "uuid": "q",
                                   "attachment": ["type": "queued_command", "prompt": "use tabs"]])) == nil)
        #expect(awaited.feed(claude("Done, with tabs.")) == .replied("Done, with tabs."))
    }

    @Test func interruptedMeansNoAnswer() {
        var awaited = AwaitedReply(to: "run the tests")
        _ = awaited.feed(user("run the tests"))
        #expect(awaited.feed(user("[Request interrupted by user]")) == .nothing)
        var early = AwaitedReply(to: "count")
        let prompt = line(["type": "user", "uuid": "p", "message": ["role": "user", "content": "count"]])
        #expect(early.feed(prompt + line(["type": "last-prompt", "rewound": true, "cutUuid": "p"])) == .nothing,
                "Esc before a word of it: Claude Code only logs that the prompt was taken back")
        var halfway = AwaitedReply(to: "count")
        _ = halfway.feed(user("count") + claude("one two", stop: "tool_use"))
        #expect(halfway.feed(user("[Request interrupted by user]")) == .nothing, "half an answer isn't one")
        var together = AwaitedReply(to: "run the tests")
        #expect(together.feed(user("run the tests") + user("[Request interrupted by user]")) == .nothing)
    }

    @Test func whatARequestWants() throws {
        func request(_ tool: String, _ input: [String: Any]) throws -> ApprovalRequest {
            try #require(ApprovalRequest.decode(JSONSerialization.data(withJSONObject: [
                "session_id": "s", "cwd": "/p/orbit", "tool_name": tool, "tool_input": input, "tool_use_id": "t"])))
        }
        #expect(ChatApp.wants(try request("Bash", ["command": "git push origin main"])) == "wants to push to git")
        #expect(ChatApp.wants(try request("Bash", ["command": "ls"])) == "wants to run a command")
        #expect(ChatApp.wants(try request("Edit", ["file_path": "/p/a.swift"])) == "wants to edit a file")
    }

    @Test func turnLengthsAreKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "ChatVoiceTests-\(UUID().uuidString)"))
        let monitor = ClaudeAgentsMonitor(defaults: defaults)
        func agents(_ status: String) throws -> [ClaudeAgent] {
            try ClaudeAgent.decodeList(Data(#"[{"sessionId":"s","id":"ab","name":"n","cwd":"/p/orbit","kind":"background","state":"working","status":"\#(status)"}]"#.utf8))
        }
        let start = Date()
        monitor.apply(try agents("busy"), now: start)
        monitor.apply(try agents("busy"), now: start + 20)
        monitor.apply(try agents("idle"), now: start + 45)
        #expect(monitor.lastTurn["s"] == 45)
    }
}

/// Drives a real background session (it uses your Claude account), so only when asked:
/// `VOICE_LIVE_SESSION=<session id> swift test --filter ChatVoiceLiveTests`.
@MainActor @Suite struct ChatVoiceLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOICE_LIVE_SESSION"] != nil), .timeLimit(.minutes(2)))
    func talksToAndInterruptsARealSession() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["VOICE_LIVE_SESSION"])
        let app = ChatApp()
        let monitor = ClaudeAgentsMonitor(defaults: try #require(UserDefaults(suiteName: "ChatVoiceLive")))
        app.useAgentMonitor(monitor)
        await monitor.refresh()
        let reply = try await app.ask(id, "What is 17 plus 25? Answer with just the number.")
        #expect(reply.contains("42"))

        // Once before it has written anything, once halfway.
        for seconds in [1.5, 5] {
            let long = Task { try await app.ask(id, "Write the numbers from 1 to 2000 in words, one per line.") }
            try await Task.sleep(for: .seconds(seconds))
            try await app.interrupt(id)
            let stopped = await long.result
            #expect(throws: CancellationError.self) { try stopped.get() }
            #expect(TurnState.ended(sessionID: id))

            let after = try await app.ask(id, "What is 9 times 9? Answer with just the number.")
            #expect(after.contains("81"), "it's still open")
        }
    }
}
