import Foundation

/// The repos already on this Mac, so Scott works in the copy you have instead of cloning another.
struct LocalProject: Equatable, Sendable {
    var name: String
    var path: String
    /// "owner/name" on GitHub (lowercase), if it has an origin.
    var remote: String?

    /// Folders people keep code in, looked through as well as the ones your sessions are in. Not Documents or Desktop:
    /// reading those makes macOS ask.
    static let usualFolders = ["GitHub", "Coding", "Developer", "Projects", "Code", "dev", "src", "repos"]

    /// Repos up to three folders down from where you keep code. `sessions`: the project folder of each of your
    /// sessions; of two copies of a repo, the one with the most sessions is the one you use.
    static func find(sessions: [String], home: String = NSHomeDirectory(), depth: Int = 3) -> [LocalProject] {
        let used = Dictionary(sessions.map { ($0, 1) }, uniquingKeysWith: +)
        var found: [String: LocalProject] = [:]
        for path in used.keys where isRepo(path) { found[path] = project(at: path) }
        var roots = usualFolders.map { home + "/" + $0 }
        for path in used.keys {
            let parent = (path as NSString).deletingLastPathComponent
            if parent.hasPrefix(home + "/"), !["Documents", "Desktop", "Downloads", "Library"].contains(where: {
                (parent + "/").hasPrefix(home + "/" + $0 + "/")
            }) { roots.append(parent) }
        }
        for root in Set(roots) { look(in: root, depth: depth, into: &found) }
        var seen = Set<String>()
        return found.values
            .sorted { (used[$1.path] ?? 0, $0.path) < (used[$0.path] ?? 0, $1.path) }
            .filter { $0.remote == nil || seen.insert($0.remote!).inserted }
    }

    private static func isRepo(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/.git")
    }

    private static func look(in folder: String, depth: Int, into found: inout [String: LocalProject]) {
        guard depth > 0, let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        for name in names where !name.hasPrefix(".") && name != "node_modules" {
            let path = folder + "/" + name
            var isFolder: ObjCBool = false
            guard found[path] == nil, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue,
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil else { continue }
            if isRepo(path) { found[path] = project(at: path) } else { look(in: path, depth: depth - 1, into: &found) }
        }
    }

    private static func project(at path: String) -> LocalProject {
        let config = (try? String(contentsOfFile: path + "/.git/config", encoding: .utf8)) ?? ""
        let origin = config.firstMatch(of: /\[remote "origin"\][^\[]*?url\s*=\s*(\S+)/).map { String($0.output.1) }
        return LocalProject(name: (path as NSString).lastPathComponent, path: path, remote: origin.flatMap(slug))
    }

    /// "owner/name" from any way of writing a repo: https, ssh, `owner/name`, or just `name`.
    static func slug(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"' /")).lowercased()
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == ":" }).suffix(2)
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// For Scott's instructions: "coachbot: /Users/me/GitHub/Research/coachbot", one a line.
    static func list(_ projects: [LocalProject]) -> String {
        projects.prefix(150).map { "\($0.name): \($0.path)" }.joined(separator: "\n")
    }

    /// The copy you already have of what `command` would clone, unless you asked for a clone yourself.
    static func alreadyHere(_ command: String, request: String, projects: [LocalProject]) -> LocalProject? {
        guard request.range(of: #"\b(clon\w*|cop(y|ies)|fork\w*|download)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
        else { return nil }
        // The first thing after `clone` that isn't an option is the repo.
        for match in command.matches(of: /\b(?:git|gh\s+repo)\b[^;&|\n]*?\sclone\s+((?:-\S+\s+)*)([^\s;&|]+)/) {
            guard let slug = slug(String(match.output.2)) else { continue }
            let name = slug.split(separator: "/").last.map(String.init) ?? slug
            if let project = projects.first(where: { project in
                if let remote = project.remote, slug.contains("/") { return remote == slug }
                return project.name.lowercased() == name || project.remote?.hasSuffix("/" + name) == true
            }) { return project }
        }
        return nil
    }
}
