import Foundation
import NotchKit

extension MacAssistant {
    /// Reads Do it's `stream-json` output as one status line at a time: what it's doing right now ("Running
    /// AppleScript", "Reading Trello"), and the final reply as the result. Its commentary between steps isn't shown.
    struct StatusReader: AnswerStream {
        static let starting = "Thinking"

        /// The current step, as `ToolStep.encoded` (the "text so far" the caller gets): what it's doing in words,
        /// the call behind it, and a count so each call is a new step.
        private(set) var text = StatusReader.starting
        private var steps = 0
        /// The text of the message being written now (with `--include-partial-messages`). A new message (after a
        /// tool call) starts it again, so by the end it's the answer, not the commentary before the steps.
        private var replySoFar = ""
        private(set) var result: String?
        /// The assistant's own words, in case it ends without a result line.
        private var said = ""
        private var partial = ""

        mutating func feed(_ chunk: String) -> Bool {
            partial += chunk
            var changed = false
            while let newline = partial.firstIndex(of: "\n") {
                let line = String(partial[..<newline])
                partial = String(partial[partial.index(after: newline)...])
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                switch object["type"] as? String {
                case "system" where object["subtype"] as? String == "init":
                    // Your claude.ai connectors and whether each connected for this run.
                    let unavailable = Self.unavailableConnectors(object["mcp_servers"])
                    if !unavailable.isEmpty {
                        text = ToolStep.unavailable(unavailable.joined(separator: "\n")).encoded
                        changed = true
                    }
                case "stream_event":
                    let event = object["event"] as? [String: Any]
                    if event?["type"] as? String == "message_start" {
                        replySoFar = ""
                    }
                    if let delta = event?["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                       let piece = delta["text"] as? String, !piece.isEmpty {
                        replySoFar += piece
                        text = ToolStep.reply(replySoFar).encoded
                        changed = true
                    }
                case "assistant":
                    let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                    for block in content {
                        if block["type"] as? String == "tool_use", let name = block["name"] as? String {
                            let input = block["input"] as? [String: Any] ?? [:]
                            steps += 1
                            text = ToolStep(title: Self.describe(tool: name, input: input),
                                            detail: Self.detail(tool: name, input: input), index: steps).encoded
                            changed = true
                        } else if block["type"] as? String == "text", let words = block["text"] as? String {
                            said = words
                        }
                    }
                case "result":
                    result = object["result"] as? String
                    if result?.isEmpty != false { result = said.isEmpty ? nil : said }
                    if object["is_error"] as? Bool == true, result == nil { result = "Claude couldn't do that." }
                default:
                    continue
                }
            }
            return changed
        }

        /// The call behind a step, short: the command, the URL, the search, or a connector call and its arguments.
        static func detail(tool: String, input: [String: Any]) -> String? {
            func clip(_ text: String, _ limit: Int = 160) -> String {
                let line = text.replacingOccurrences(of: "\n", with: " ⏎ ")
                return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
            }
            switch tool {
            case "Bash": return (input["command"] as? String).map { clip($0) }
            case "WebFetch": return input["url"] as? String
            case "WebSearch": return (input["query"] as? String).map { "“\($0)”" }
            case "Read", "Write", "Edit": return (input["file_path"] as? String).map { ($0 as NSString).abbreviatingWithTildeInPath }
            case "Glob", "Grep": return (input["pattern"] as? String).map { clip($0) }
            default:
                let name = tool.hasPrefix("mcp__") ? (tool.components(separatedBy: "__").last ?? tool) : tool
                let arguments = input.keys.sorted().compactMap { key -> String? in
                    guard let value = input[key] else { return nil }
                    let text = (value as? String) ?? (value as? NSNumber)?.stringValue
                    return text.map { "\(key): \(clip($0, 40))" }
                }
                return clip(arguments.isEmpty ? name : "\(name)(\(arguments.prefix(3).joined(separator: ", ")))")
            }
        }

        /// The claude.ai connectors in an init message's `mcp_servers` that aren't connected ("Trello").
        static func unavailableConnectors(_ servers: Any?) -> [String] {
            (servers as? [[String: Any]] ?? []).compactMap { server in
                guard let name = server["name"] as? String, name.hasPrefix("claude.ai "),
                      (server["status"] as? String) != "connected" else { return nil }
                return String(name.dropFirst("claude.ai ".count))
            }
        }

        /// "Opening Spotify", "Running AppleScript in Music", "Reading Trello", "Searching the web".
        static func describe(tool: String, input: [String: Any]) -> String {
            switch tool {
            case "Bash":
                return describe(command: input["command"] as? String ?? "")
            case "WebSearch":
                return "Searching the web"
            case "WebFetch":
                return (input["url"] as? String).flatMap { URL(string: $0)?.host() }.map { "Reading \(trimmedHost($0))" }
                    ?? "Reading a page"
            case "Read", "Glob", "Grep":
                return "Looking through files"
            default:
                guard tool.hasPrefix("mcp__") else { return "Working" }
                let parts = tool.components(separatedBy: "__")
                // mcp__claude_ai_Trello__trelloReadBoard → "Trello"
                let service = (parts.count > 1 ? parts[1] : "").replacingOccurrences(of: "claude_ai_", with: "")
                    .replacingOccurrences(of: "_", with: " ")
                let action = (parts.last ?? "").lowercased()
                let verb: String
                if ["search", "query"].contains(where: action.contains) { verb = "Searching" }
                else if ["write", "update", "move", "set"].contains(where: action.contains) { verb = "Updating" }
                else if ["create", "add", "upload"].contains(where: action.contains) { verb = "Adding to" }
                else if action.contains("delete") || action.contains("remove") { verb = "Removing from" }
                else { verb = "Reading" }
                return "\(verb) \(service.isEmpty ? "a connected app" : service)"
            }
        }

        static func describe(command: String) -> String {
            let words = command.split(separator: " ").map(String.init)
            switch words.first.map({ ($0 as NSString).lastPathComponent }) {
            case "open":
                if let app = words.firstIndex(of: "-a").flatMap({ words.indices.contains($0 + 1) ? words[$0 + 1] : nil }) {
                    return "Opening " + app.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
                if let target = words.last(where: { !$0.hasPrefix("-") && $0 != "open" })?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) {
                    if let host = URL(string: target)?.host() { return "Opening " + trimmedHost(host) }
                    return "Opening " + (target as NSString).lastPathComponent
                }
                return "Opening"
            case "osascript":
                if let range = command.range(of: #"tell (application|app) \\?"([^"\\]+)"#, options: .regularExpression) {
                    let app = command[range].components(separatedBy: "\"").dropFirst().first?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\\")) ?? ""
                    if !app.isEmpty, app != "System Events" { return "Controlling \(app)" }
                }
                return "Running AppleScript"
            case "shortcuts":
                if words.count > 2, words[1] == "run" {
                    return "Running “\(words[2...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))”"
                }
                return "Checking your Shortcuts"
            case "defaults":
                return "Changing a setting"
            default:
                return "Running a command"
            }
        }

        static func trimmedHost(_ host: String) -> String {
            host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
    }
}
