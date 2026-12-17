import Foundation
import Testing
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

    @Test func gateAnswersInPreToolUseShape() {
        let output = MacAssistant.gateOutput(allow: false, reason: "no")
        let specific = output["hookSpecificOutput"] as? [String: String]
        #expect(specific == ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "no"])
        #expect(MacAssistant.alwaysKey(tool: "Bash", summary: "osascript x") == "Bash:osascript x")
        #expect(MacAssistant.alwaysKey(tool: "mcp__trello__add_card", summary: "x") == "mcp__trello__add_card")
    }
}
