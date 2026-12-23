import Foundation
import NotchKit

/// "Clone my repo and start a Claude Code session in it": Do it does the cloning, then ends its reply with a
/// `START_SESSION {"folder": …, "task": …}` line, and NotchMan starts the session here on the Mac. Do it can't do that
/// itself: `claude --bg` refuses a folder you haven't trusted yet, which a fresh clone never is.
struct AssistantSession: Equatable {
    static let marker = "START_SESSION"
    /// What a session starts on when you didn't say.
    static let defaultTask = "Look over this project and tell me in a few sentences what it is and how to run it. "
        + "Don't change anything; I'll say what to do next."

    var folder: String
    var task: String

    /// You asked for a session (or an agent) in so many words. Only then is the marker followed, so nothing it read
    /// on the way (a web page, a README) can start one. "Cloud code" is how "Claude Code" is often heard.
    static func asked(in request: String) -> Bool {
        let words = " " + VoiceRouting.normalized(request) + " "
        return [" session ", " sessions ", " agent ", " agents ", " claude code ", " cloud code "].contains { words.contains($0) }
    }

    /// The session a finished reply asks for, if any.
    static func requested(in reply: String) -> AssistantSession? {
        guard let line = reply.components(separatedBy: .newlines)
                .last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }),
              let brace = line.firstIndex(of: "{"),
              let json = try? JSONSerialization.jsonObject(with: Data(line[brace...].utf8)) as? [String: Any],
              let folder = json["folder"] as? String else { return nil }
        let task = (json["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AssistantSession(folder: (folder as NSString).expandingTildeInPath,
                                task: task.isEmpty ? defaultTask : task)
    }

    /// The reply without the marker line, also while it's still being written ("…in it.\nSTART_SE"): it's shown and
    /// read out as it arrives.
    static func visible(_ reply: String) -> String {
        var lines = reply.components(separatedBy: "\n")
        lines.removeAll { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }
        if let last = lines.last?.trimmingCharacters(in: .whitespaces), !last.isEmpty, marker.hasPrefix(last) {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A real folder inside your home folder (not the home folder itself): starting there means trusting it.
    static func canStart(in folder: String, home: String = NSHomeDirectory()) -> Bool {
        let path = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        var isFolder: ObjCBool = false
        return path.hasPrefix(home + "/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            && isFolder.boolValue
    }

    /// Where you keep your projects: the folder most of `projects` are in, else ~/GitHub or ~/Developer if there is
    /// one, else home.
    static func projectsFolder(_ projects: [String], home: String = NSHomeDirectory()) -> String {
        var counts: [String: Int] = [:]
        for project in Set(projects) where project.hasPrefix(home + "/") {
            let parent = (project as NSString).deletingLastPathComponent
            if parent != home { counts[parent, default: 0] += 1 }
        }
        if let best = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { return best.key }
        return ["GitHub", "Developer"].map { home + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) } ?? home
    }
}

extension ChatApp {
    /// Sessions Scott starts work on their own, stopping only for risky actions: you're talking, not at the keyboard to
    /// approve each step.
    static let spokenMode = AgentMode.auto

    /// Starts the session a "Do it" reply asked for, and returns what to say.
    func startSession(_ session: AssistantSession, reply: String) async -> String {
        let name = (session.folder as NSString).lastPathComponent
        guard AssistantSession.canStart(in: session.folder) else {
            return reply + " I couldn't start the session: there's no folder at \(name)."
        }
        do {
            try await agentMonitor.dispatch(prompt: session.task, in: session.folder, mode: Self.spokenMode)
            return reply.isEmpty ? "Started a Claude Code session in \(name)." : reply
        } catch {
            return "The session in \(name) didn't start: \(error.localizedDescription)"
        }
    }
}
