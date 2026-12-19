import NotchKit

extension NotchEngine {
    /// The apps on this Mac in the command bar: type "spot" for Spotify. (Spoken "open/quit <app>" is matched by
    /// rules instead. They aren't offered to Jev: describing every app for it took about a second on the main
    /// thread, and the rules already cover them.)
    static func macAppCommands(_ query: String) -> NotchCommands {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return .none }
        let installed = InstalledApps.shared
        let items = installed.apps.map { app in
            CommandItem(id: "macapp:" + app.url.path, title: app.name, symbol: "app.dashed", kind: "App",
                        keywords: ["open", "launch"]) {
                Task { await installed.open(app) }
            }
        }
        return NotchCommands(items: items)
    }
}
