import AppKit
import Carbon.HIToolbox

/// The system-wide shortcut that opens the notch from anywhere. Carbon's hot keys need no Accessibility
/// permission (unlike a global key monitor) and swallow the keystroke so it doesn't reach the front app.
@MainActor
final class HotKey {
    enum Preset: String, CaseIterable, Identifiable {
        case optionSpace, controlSpace, commandShiftSpace, optionN, off

        var id: String { rawValue }

        var title: String {
            switch self {
            case .optionSpace: "⌥ Space"
            case .controlSpace: "⌃ Space"
            case .commandShiftSpace: "⇧⌘ Space"
            case .optionN: "⌥ N"
            case .off: "Off"
            }
        }

        fileprivate var keyCode: UInt32 {
            self == .optionN ? UInt32(kVK_ANSI_N) : UInt32(kVK_Space)
        }

        fileprivate var modifiers: UInt32 {
            switch self {
            case .optionSpace, .optionN: UInt32(optionKey)
            case .controlSpace: UInt32(controlKey)
            case .commandShiftSpace: UInt32(cmdKey | shiftKey)
            case .off: 0
            }
        }
    }

    static let defaultsKey = "globalHotKey"

    static var preset: Preset {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Preset.init) ?? .optionSpace
    }

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var registered: Preset?
    /// Called with true when the shortcut goes down and false when it's released (holding it is talking).
    private let action: @MainActor (_ pressed: Bool) -> Void

    /// Carbon calls back through a C function with no context, so the live instance is kept here.
    nonisolated(unsafe) private static var current: HotKey?

    init(action: @escaping @MainActor (_ pressed: Bool) -> Void) {
        self.action = action
        Self.current = self
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.current?.action(pressed) } }
            return noErr
        }, 2, &specs, nil, &handlerRef)
    }

    /// Registers the shortcut chosen in Settings (cheap to call again; only re-registers on change).
    func update() {
        let preset = Self.preset
        guard preset != registered else { return }
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registered = preset
        guard preset != .off else { return }
        let id = EventHotKeyID(signature: OSType(0x4E_4D_41_4E), id: 1)  // "NMAN"
        RegisterEventHotKey(preset.keyCode, preset.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

/// Tap or hold: a quick press of the shortcut toggles the command bar; holding it past `threshold` talks, until
/// it's released. Key repeats while held are ignored.
struct HoldToTalk {
    enum Action: Equatable { case none, toggleBar, startTalking, finishTalking }

    var threshold: Duration = .milliseconds(220)
    private(set) var isDown = false
    private(set) var isTalking = false

    /// The key went down; false for a repeat (already down).
    mutating func press() -> Bool {
        guard !isDown else { return false }
        isDown = true
        return true
    }

    /// `threshold` after a press.
    mutating func held() -> Action {
        guard isDown, !isTalking else { return .none }
        isTalking = true
        return .startTalking
    }

    mutating func release() -> Action {
        guard isDown else { return .none }
        isDown = false
        if isTalking {
            isTalking = false
            return .finishTalking
        }
        return .toggleBar
    }
}
