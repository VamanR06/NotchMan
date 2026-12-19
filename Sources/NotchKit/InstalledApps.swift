import AppKit
import Foundation

/// The apps on this Mac, found by name for "open Spotify" and "quit Slack": instant, no model involved.
@MainActor
public final class InstalledApps {
    public static let shared = InstalledApps()

    public struct App: Equatable, Sendable {
        public let name: String
        public let url: URL
    }

    private var cached: [App] = []
    private var scannedAt: Date?

    static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                          "/System/Applications/Utilities", NSHomeDirectory() + "/Applications",
                          "/System/Library/CoreServices/Applications"]

    public init() {}

    /// Every app, rescanned at most every ten minutes.
    public var apps: [App] {
        if let scannedAt, Date().timeIntervalSince(scannedAt) < 600 { return cached }
        cached = Self.scan()
        scannedAt = Date()
        return cached
    }

    static func scan() -> [App] {
        var seen = Set<String>()
        var apps: [App] = [App(name: "Finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))]
        for folder in folders {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for file in names where file.hasSuffix(".app") {
                let name = String(file.dropLast(4))
                guard seen.insert(name.lowercased()).inserted else { continue }
                apps.append(App(name: name, url: URL(fileURLWithPath: folder).appending(path: file)))
            }
        }
        return apps
    }

    /// The app `spoken` names ("spotify", "vs code", "chrome"), if one is a clear match.
    public func find(_ spoken: String) -> App? {
        Self.best(spoken, in: apps)
    }

    /// Exact name first (letters only), then a name that starts with it ("chrome" → Google Chrome, "code" →
    /// Visual Studio Code by its initials or last word), then a near miss of a whole name ("spotfy").
    /// What people call apps that their names don't say.
    nonisolated static let aliases: [String: String] = [
        "vscode": "Visual Studio Code", "code": "Visual Studio Code", "settings": "System Settings",
        "systempreferences": "System Settings", "preferences": "System Settings", "word": "Microsoft Word",
        "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook",
        "teams": "Microsoft Teams", "terminal": "Terminal", "iterm": "iTerm", "facetime": "FaceTime",
        "appstore": "App Store", "chatgpt": "ChatGPT", "claude": "Claude",
    ]

    nonisolated static func best(_ spoken: String, in apps: [App]) -> App? {
        let key = letters(spoken)
        guard key.count >= 2 else { return nil }
        if let exact = apps.first(where: { letters($0.name) == key }) { return exact }
        if let alias = aliases[key], let app = apps.first(where: { $0.name == alias }) { return app }
        let words = { (app: App) in app.name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let byWord = apps.filter { app in
            let parts = words(app)
            return parts.contains(key) || parts.last.map { letters($0) == key } == true
                || String(parts.compactMap(\.first)) == key
                || letters(parts.dropFirst().joined()) == key
        }
        if byWord.count == 1 { return byWord[0] }
        let prefixed = apps.filter { letters($0.name).hasPrefix(key) }
        if prefixed.count >= 1, key.count >= 3 { return prefixed.min { $0.name.count < $1.name.count } }
        let near = apps.map { ($0, VocabularyFix.distance(key, letters($0.name))) }
            .filter { Double($0.1) <= max(1, Double(key.count) * 0.2) }
            .min { $0.1 < $1.1 }
        return near?.0
    }

    nonisolated static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    @discardableResult
    public func open(_ app: App) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return (try? await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)) != nil
    }

    /// Asks it to quit (it can still ask to save); false if it isn't running.
    @discardableResult
    public func quit(_ app: App) -> Bool {
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }
        running.forEach { $0.terminate() }
        return !running.isEmpty
    }
}
