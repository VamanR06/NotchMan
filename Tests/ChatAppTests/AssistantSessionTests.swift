import Foundation
import Testing
import NotchKit
@testable import ChatApp

/// "Clone my repo and start a Claude Code session": Do it clones, NotchMan starts the session on this Mac.
@Suite struct AssistantSessionTests {
    @Test func onlyWhenYouAskedForASession() {
        for request in ["Could you um make a new cloud code session and um clone my distance marker repo?",
                        "clone it and start an agent on the tests", "open Claude Code in JobManager"] {
            #expect(AssistantSession.asked(in: request), "\(request)")
        }
        for request in ["clone my distance marker repo", "what's in this readme", "travel agency hours"] {
            #expect(!AssistantSession.asked(in: request), "\(request)")
        }
    }

    @Test func readsTheFolderAndTask() {
        let reply = "Cloned DistanceMarker and started a session.\nSTART_SESSION {\"folder\":\"/Users/me/GitHub/DistanceMarker\",\"task\":\"fix {braces}\"}"
        #expect(AssistantSession.requested(in: reply)
            == AssistantSession(folder: "/Users/me/GitHub/DistanceMarker", task: "fix {braces}"))
        #expect(AssistantSession.requested(in: "START_SESSION {\"folder\":\"/x\",\"task\":\"\"}")?.task == AssistantSession.defaultTask)
        #expect(AssistantSession.requested(in: "Done.") == nil)
        #expect(AssistantSession.requested(in: "START_SESSION please") == nil)
    }

    @Test func theMarkerIsNeverShownOrReadOut() {
        let full = "Cloned it.\nSTART_SESSION {\"folder\":\"/x\"}"
        for end in full.indices {
            let shown = AssistantSession.visible(String(full[..<end]))
            #expect("Cloned it.".hasPrefix(shown), "\(shown)")
        }
        #expect(AssistantSession.visible(full) == "Cloned it.")
        #expect(AssistantSession.visible("Two lines.\nBoth stay.") == "Two lines.\nBoth stay.")
    }

    @Test func onlyRealFoldersInsideHome() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let repo = home.appending(path: "GitHub/Repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AssistantSession.canStart(in: repo.path, home: home.path))
        #expect(!AssistantSession.canStart(in: home.path, home: home.path))
        #expect(!AssistantSession.canStart(in: repo.path + "/missing", home: home.path))
        #expect(!AssistantSession.canStart(in: repo.path + "/../../..", home: home.path))
        #expect(!AssistantSession.canStart(in: "/usr", home: home.path))
        #expect(AssistantSession.projectsFolder([], home: home.path) == home.path + "/GitHub")
    }

    @Test func clonesGoWhereYourProjectsAre() {
        #expect(AssistantSession.projectsFolder(["/u/me/GitHub/A", "/u/me/GitHub/B", "/u/me/Coding/C", "/u/me/D", "/tmp/x/E"],
                                                home: "/u/me") == "/u/me/GitHub")
    }

    @MainActor @Test func doItKnowsHowAndCanFindHomebrew() {
        let args = MacAssistant.arguments(request: "x", frontmostApp: nil, session: ("a", false), model: "haiku", token: "T",
                                          projects: "/u/me/GitHub")
        #expect(args[1].contains("gh repo clone owner/name /u/me/GitHub/name"))
        #expect(args[1].contains("START_SESSION {\"folder\":"))
        #expect(MacAssistant.searchPath("/usr/bin:/usr/local/bin", home: "/u/me")
            == "/usr/bin:/usr/local/bin:/opt/homebrew/bin:/u/me/.local/bin")
    }

    @Test func cloudCodeIsClaudeCode() {
        let names = ["Claude", "Claude Code", "NotchMan"]
        #expect(VocabularyFix.correct("make a new cloud code session", names: names) == "make a new Claude Code session")
        #expect(VocabularyFix.correct("back it up to the cloud", names: names) == "back it up to the cloud")
    }

    /// Not a test: writes Do it's real prompt for a live check when asked to.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DUMP_PROMPT"] != nil)) func dumpPrompt() throws {
        let env = ProcessInfo.processInfo.environment
        let args = MacAssistant.arguments(request: env["DUMP_REQUEST"] ?? "", frontmostApp: nil, session: ("a", false),
                                          model: "haiku", token: "T", projects: env["DUMP_PROJECTS"] ?? "",
                                          local: LocalProject.find(sessions: (env["DUMP_SESSIONS"] ?? "").components(separatedBy: ":")))
        try args[1].write(toFile: env["DUMP_PROMPT"]!, atomically: true, encoding: .utf8)
    }
}
