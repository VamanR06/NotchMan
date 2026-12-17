import NotchKit

extension NotchEngine {
    /// The apps on this Mac in the command bar (type "spot" for Spotify) and for Jev ("pull up my music app"):
    /// opening one is instant; quitting asks first.
    static func macAppCommands(_ query: String) -> NotchCommands {
        let installed = InstalledApps.shared
        let apps = installed.apps
        let items = query.trimmingCharacters(in: .whitespaces).isEmpty ? [] : apps.map { app in
            CommandItem(id: "macapp:" + app.url.path, title: app.name, symbol: "app.dashed", kind: "App",
                        keywords: ["open", "launch"]) {
                Task { await installed.open(app) }
            }
        }
        let choices = apps.map { CommandChoice(id: $0.url.path, label: $0.name) }
        let parameter = CommandParameter(name: "app", description: "Mac app", choices: choices)
        let app = { (choice: CommandChoice?) in apps.first { $0.url.path == choice?.id } }
        let actions = [
            CommandAction(id: "open_app", description: "Open (launch or switch to) an app on this Mac", risk: .safe,
                          symbol: "arrow.up.forward.app.fill", parameters: [parameter],
                          summary: { app($0["app"]).map(\.name) ?? "Open app" },
                          perform: { choices in if let found = app(choices["app"]) { Task { await installed.open(found) } } }),
            CommandAction(id: "quit_app", description: "Quit an app that's running on this Mac", risk: .confirm,
                          symbol: "xmark.app.fill", parameters: [parameter],
                          summary: { "Quit " + (app($0["app"]).map(\.name) ?? "app") },
                          perform: { choices in if let found = app(choices["app"]) { installed.quit(found) } }),
        ]
        return NotchCommands(items: items, actions: actions)
    }
}
