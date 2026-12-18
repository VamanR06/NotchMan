import AppKit
import CoreGraphics
import Foundation

/// Letting Do it see your screen: a screenshot of the display the mouse is on, into a private temporary folder,
/// taken only for a request that needs it and deleted when the request is done. macOS asks once for Screen
/// Recording permission (without it, a screenshot shows only the desktop).
enum ScreenLook {
    static let folder = FileManager.default.temporaryDirectory.appending(path: "notchman-screen", directoryHint: .isDirectory)

    /// Words that mean the request is about what's on screen.
    static let cues = ["on my screen", "on the screen", "on screen", "my screen", "the screen", "this problem",
                       "this question", "this error", "this page", "this window", "this code", "this email",
                       "what i'm looking at", "what im looking at", "what i am looking at", "looking at", "see this",
                       "read this", "solve this", "explain this", "what's this", "whats this", "this one here",
                       "in front of me"]

    static func mentionsScreen(_ request: String) -> Bool {
        let text = " " + request.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return cues.contains { text.contains($0) }
    }

    /// Asks for Screen Recording the first time (macOS shows its own prompt); true once it's allowed.
    @discardableResult
    static func ensureAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }

    /// The display the mouse is on, numbered the way `screencapture -D` counts them (1 is the main display).
    @MainActor
    static func cursorDisplayNumber() -> Int {
        let point = NSEvent.mouseLocation
        let index = NSScreen.screens.firstIndex { $0.frame.contains(point) } ?? 0
        return index + 1
    }

    /// The command that takes a screenshot into `folder`, for Claude to run and NotchMan to run itself.
    static func command(display: Int, to file: URL) -> [String] {
        ["-x", "-t", "png", "-D", String(display), file.path]
    }

    /// Takes one now; the file, or nil if it couldn't.
    @MainActor
    static func capture() async -> URL? {
        ensureAccess()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: "screen-\(UUID().uuidString.prefix(8)).png")
        let arguments = command(display: cursorDisplayNumber(), to: file)
        let ran = try? await Shell.run("/usr/sbin/screencapture", arguments, timeout: 10)
        _ = ran
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// A screenshot command Claude may run without asking: `screencapture` writing only into `folder`.
    static func isScreenshot(_ command: String) -> Bool {
        let words = command.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        guard let program = words.first, (program as NSString).lastPathComponent == "screencapture" else { return false }
        guard command.range(of: #"[;&|<>`]|\$\("#, options: .regularExpression) == nil else { return false }
        let files = words.dropFirst().filter { !$0.hasPrefix("-") && Int($0) == nil && $0 != "png" && $0 != "jpg" }
        return files.count == 1 && files[0].hasPrefix(folder.path)
    }

    static func clean() {
        try? FileManager.default.removeItem(at: folder)
    }
}
