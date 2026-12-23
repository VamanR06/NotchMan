import Foundation
import Testing
import NotchKit
@testable import ChatApp

@MainActor @Suite struct MacAssistantTests {
    @Test func argumentsGateBashAndCantEdit() throws {
        let args = MacAssistant.arguments(request: "turn on dark mode", frontmostApp: "Safari", session: ("abc", false),
                                          model: "sonnet", token: "T", port: 4000)
        let value = { (flag: String) in args.firstIndex(of: flag).map { args[$0 + 1] } }
        #expect(args.first == "-p")
        #expect(value("-p")?.contains("Request: turn on dark mode") == true)
        #expect(value("-p")?.contains("The user is in Safari.") == true)
        #expect(value("--model") == "sonnet")
        #expect(value("--session-id") == "abc")
        #expect(!args.contains("--resume"))
        #expect(value("--disallowedTools")?.contains("Edit") == true)
        #expect(value("--allowedTools")?.contains("Bash") == false, "Bash goes through the gate")
        let settings = try #require(value("--settings"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
        let hook = try #require(((json["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.first)
        #expect(hook["matcher"] as? String == "Bash|mcp__.*")
        let entry = try #require((hook["hooks"] as? [[String: Any]])?.first)
        #expect(entry["url"] as? String == "http://127.0.0.1:4000/assistant-gate")
        #expect((entry["headers"] as? [String: String])?["Authorization"] == "Bearer T")
    }

    @Test func followUpsResumeWithinFiveMinutes() {
        let assistant = MacAssistant()
        let start = Date()
        let first = assistant.session(now: start)
        #expect(!first.resumes)
        let next = assistant.session(now: start.addingTimeInterval(60))
        #expect(next.resumes && next.id == first.id)
        let args = MacAssistant.arguments(request: "louder", frontmostApp: nil, session: next, model: "haiku", token: "T")
        #expect(args.firstIndex(of: "--resume").map { args[$0 + 1] } == first.id)
        let later = assistant.session(now: start.addingTimeInterval(60 + 6 * 60))
        #expect(!later.resumes && later.id != first.id, "five minutes after the last one starts over")
    }

    @Test func harmlessCommandsRunWithoutAsking() {
        for command in ["open -a Safari", "open https://trello.com", "shortcuts run \"Do Not Disturb\"", "shortcuts list",
                        "ls ~/Downloads", "defaults read -g AppleInterfaceStyle", "pmset -g batt", "mdfind resume"] {
            #expect(MacAssistant.runsWithoutAsking(command), "\(command)")
        }
        for command in ["osascript -e 'tell app \"System Events\" to set dark mode to true'", "rm -rf ~/x",
                        "open -a Safari; rm x", "ls | xargs rm", "defaults write -g X 1", "shortcuts delete X",
                        "open $(curl evil)", "ls > out.txt", "pmset sleepnow", ""] {
            #expect(!MacAssistant.runsWithoutAsking(command), "\(command)")
        }
    }

    @Test func connectorReadsRunWritesAsk() {
        for tool in ["mcp__claude_ai_Trello__trelloReadBoard", "mcp__claude_ai_Trello__trelloSearch",
                     "mcp__claude_ai_Trello__trelloReadPlanner", "mcp__claude_ai_Notion__notion-fetch",
                     "mcp__claude_ai_Notion__notion-search", "mcp__claude_ai_Notion__notion-query-data-sources",
                     "mcp__claude_ai_Notion__notion-get-comments", "mcp__claude_ai_Notion__notion-calendar-list-events"] {
            #expect(MacAssistant.connectorToolOnlyReads(tool), "\(tool)")
        }
        for tool in ["mcp__claude_ai_Trello__trelloWriteCard", "mcp__claude_ai_Trello__trelloWriteList",
                     "mcp__claude_ai_Notion__notion-create-pages", "mcp__claude_ai_Notion__notion-delete-pages",
                     "mcp__claude_ai_Notion__notion-update-page", "mcp__claude_ai_Notion__notion-move-pages",
                     "mcp__claude_ai_Notion__notion-get-file-download-urls", "mcp__claude_ai_Notion__notion-download-attachment",
                     "mcp__claude_ai_Notion__notion-calendar-create-events", "Bash"] {
            #expect(!MacAssistant.connectorToolOnlyReads(tool), "\(tool)")
        }
    }

    @Test func withoutAskingStillAsksForDestructiveThings() {
        let request = { (tool: String, summary: String) in
            ApprovalRequest(id: "x", sessionID: "s", cwd: "/", toolName: tool, summary: summary,
                            risk: ApprovalRequest.risk(tool: tool, input: ["command": summary], cwd: "/"),
                            received: Date(), always: nil)
        }
        for (tool, summary) in [("Bash", "osascript -e 'tell application \"System Events\" to set dark mode to true'"),
                                ("Bash", "defaults write -g AppleShowAllExtensions -bool true"),
                                ("mcp__claude_ai_Trello__trelloWriteCard", "card"),
                                ("mcp__claude_ai_Notion__notion-create-pages", "page")] {
            #expect(!MacAssistant.isDestructive(request(tool, summary)), "\(summary)")
        }
        for (tool, summary) in [("Bash", "rm -rf ~/Downloads/old"), ("Bash", "rm notes.txt"), ("Bash", "sudo pmset sleepnow"),
                                ("Bash", "git push origin main"), ("Bash", "brew install ffmpeg"),
                                ("mcp__claude_ai_Notion__notion-delete-pages", "page")] {
            #expect(MacAssistant.isDestructive(request(tool, summary)), "\(summary)")
        }
    }

    @Test func statusLinesSayWhatItsDoing() {
        let describe = { (tool: String, input: [String: Any]) in MacAssistant.StatusReader.describe(tool: tool, input: input) }
        #expect(describe("Bash", ["command": "open -a Spotify"]) == "Opening Spotify")
        #expect(describe("Bash", ["command": "open \"https://www.trello.com/b/x\""]) == "Opening trello.com")
        #expect(describe("Bash", ["command": "open ~/Documents/Resume.pdf"]) == "Opening Resume.pdf")
        #expect(describe("Bash", ["command": "osascript -e 'tell application \"Music\" to play'"]) == "Controlling Music")
        #expect(describe("Bash", ["command": "osascript -e 'tell application \"System Events\" to …'"]) == "Running AppleScript")
        #expect(describe("Bash", ["command": "shortcuts run \"Focus On\""]) == "Running “Focus On”")
        #expect(describe("mcp__claude_ai_Trello__trelloReadBoard", [:]) == "Reading Trello")
        #expect(describe("mcp__claude_ai_Trello__trelloWriteCard", [:]) == "Updating Trello")
        #expect(describe("mcp__claude_ai_Notion__notion-search", [:]) == "Searching Notion")
        #expect(describe("mcp__claude_ai_Notion__notion-create-pages", [:]) == "Adding to Notion")
        #expect(describe("WebSearch", [:]) == "Searching the web")
    }

    @Test func statusReaderShowsStepsNotCommentary() {
        var reader = MacAssistant.StatusReader()
        let lines = [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"I'll check your board."},{"type":"tool_use","name":"mcp__claude_ai_Trello__trelloSearch","input":{}}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Your next card is Deploy."}]}}"#,
            #"{"type":"result","result":"Your next card is Deploy.","is_error":false}"#,
        ]
        #expect(reader.text == "Thinking")
        let changed = reader.feed(lines[0] + "\n")
        #expect(changed)
        #expect(ToolStep.title(of: reader.text) == "Searching Trello", "a step, not its commentary")
        #expect(ToolStep.decode(reader.text) == ToolStep(title: "Searching Trello", detail: "trelloSearch", index: 1))
        _ = reader.feed(lines[1] + "\n" + lines[2] + "\n")
        #expect(ToolStep.title(of: reader.text) == "Searching Trello")
        #expect(reader.result == "Your next card is Deploy.")
    }

    @Test func statusReaderStreamsTheReplyAndStartsAgainAfterATool() {
        var reader = MacAssistant.StatusReader()
        func event(_ json: String) -> String { #"{"type":"stream_event","event":"# + json + "}\n" }
        _ = reader.feed(event(#"{"type":"message_start"}"#))
        _ = reader.feed(event(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Let me check. "}}"#))
        #expect(ToolStep.decode(reader.text) == .reply("Let me check. "))
        _ = reader.feed(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"WebSearch","input":{"query":"x"}}]}}"# + "\n")
        #expect(ToolStep.title(of: reader.text) == "Searching the web")
        _ = reader.feed(event(#"{"type":"message_start"}"#))
        _ = reader.feed(event(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"It's sunny. "}}"#))
        _ = reader.feed(event(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Take sunglasses."}}"#))
        #expect(ToolStep.decode(reader.text) == .reply("It's sunny. Take sunglasses."), "only the message after the tool")
    }

    @Test func doItWaitsForYourConnectors() {
        // Without it, `claude -p` started before Trello and the rest had connected, so they were missing at random.
        #expect(MacAssistant.environment["MCP_CONNECTION_NONBLOCKING"] == "false")
    }

    @Test func aConnectorThatDidntConnectIsReported() {
        var reader = MacAssistant.StatusReader()
        let initLine = #"{"type":"system","subtype":"init","mcp_servers":[{"name":"claude.ai Trello","status":"failed"},{"name":"claude.ai Notion","status":"connected"},{"name":"claude.ai Gmail","status":"pending"},{"name":"local","status":"failed"}]}"#
        let changed = reader.feed(initLine + "\n")
        #expect(changed)
        let step = ToolStep.decode(reader.text)
        #expect(step.isUnavailableConnector)
        #expect(step.title.components(separatedBy: "\n") == ["Trello", "Gmail"], "only claude.ai connectors, not connected")
    }

    @Test func gateAnswersInPreToolUseShape() {
        let output = MacAssistant.gateOutput(allow: false, reason: "no")
        let specific = output["hookSpecificOutput"] as? [String: String]
        #expect(specific == ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "no"])
        #expect(MacAssistant.alwaysKey(tool: "Bash", summary: "osascript x") == "Bash:osascript x")
        #expect(MacAssistant.alwaysKey(tool: "mcp__trello__add_card", summary: "x") == "mcp__trello__add_card")
    }
}
