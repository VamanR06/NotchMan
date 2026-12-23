import Foundation
import Testing
@testable import ChatApp

@Suite struct LocalProjectsTests {
    private func repo(_ path: String, _ origin: String) throws {
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        try "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = \(origin)\n\tfetch = +refs\n"
            .write(toFile: path + "/.git/config", atomically: true, encoding: .utf8)
    }

    @Test func findsNestedReposAndPrefersTheCopyYouUse() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try repo(home + "/Coding/coachbot", "https://github.com/umich/coachbot.git")
        try repo(home + "/GitHub/Research/coachbot", "git@github.com:umich/coachbot.git")
        try repo(home + "/GitHub/Orbit", "https://github.com/me/orbit")
        let used = home + "/GitHub/Research/coachbot"
        let found = LocalProject.find(sessions: [used, used], home: home)
        #expect(found.map(\.path) == [used, home + "/GitHub/Orbit"])
        #expect(LocalProject.list(found).hasPrefix("coachbot: \(used)\n"))
    }

    @Test func aCloneOfWhatYouHaveIsRefused() {
        let projects = [LocalProject(name: "coachbot", path: "/g/coachbot", remote: "umich/coachbot"),
                        LocalProject(name: "orbit-old", path: "/g/orbit-old", remote: "me/orbit")]
        func here(_ command: String, _ request: String = "make a session in coachbot") -> String? {
            LocalProject.alreadyHere(command, request: request, projects: projects)?.path
        }
        #expect(here("gh repo clone umich/coachbot ~/Coding/coachbot") == "/g/coachbot")
        #expect(here("cd ~/Coding && git clone --depth=1 https://github.com/umich/coachbot.git") == "/g/coachbot")
        #expect(here("git clone git@github.com:Umich/Coachbot.git x") == "/g/coachbot")
        #expect(here("gh repo clone coachbot") == "/g/coachbot")
        #expect(here("gh repo clone me/orbit") == "/g/orbit-old", "under another folder name")
        #expect(here("gh repo clone someone/coachbot") == nil, "a different repo")
        #expect(here("git status") == nil)
        #expect(here("gh repo clone umich/coachbot", "clone coachbot into my test folder") == nil, "you asked for it")
    }
}
