import AppKit
import SwiftUI

// SwiftUI rebuilds an open `Menu` or `.contextMenu` whenever anything in its window redraws (another row's hover, a
// dock icon, a clock tick), which closes the submenu you're pointing at. In the notch something nearly always redraws
// as the pointer moves. These menus are built when you click and have a view tree of their own, so nothing in the
// notch reaches them. Use them for any menu that has a submenu.

public extension View {
    /// `.contextMenu` whose submenus stay open while the notch redraws behind it.
    @ViewBuilder
    func stableContextMenu<Items: View>(@ViewBuilder _ items: @escaping () -> Items) -> some View {
        if #available(macOS 14.4, *) {
            overlay(MenuOpener(opensOn: .rightClick, items: items))
        } else {
            contextMenu(menuItems: items)
        }
    }
}

/// `Menu` (borderless, no arrow) whose submenus stay open while the notch redraws behind it.
public struct StableMenu<Items: View, Label: View>: View {
    private let items: () -> Items
    private let label: () -> Label

    public init(@ViewBuilder _ items: @escaping () -> Items, @ViewBuilder label: @escaping () -> Label) {
        self.items = items
        self.label = label
    }

    public var body: some View {
        if #available(macOS 14.4, *) {
            label()
                .contentShape(Rectangle())
                .overlay(MenuOpener(opensOn: .click, items: items))
                .accessibilityRepresentation { menu }
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu(content: items, label: label)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

@available(macOS 14.4, *)
private struct MenuOpener<Items: View>: NSViewRepresentable {
    let opensOn: MenuOpenerView.Trigger
    let items: () -> Items

    func makeNSView(context: Context) -> MenuOpenerView { MenuOpenerView(opensOn: opensOn) }
    func updateNSView(_ view: MenuOpenerView, context: Context) {
        view.makeMenu = { NSHostingMenu(rootView: items()) }
    }
}

/// Lies over a view and takes only the clicks that open its menu; everything else goes to the view underneath.
final class MenuOpenerView: NSView {
    enum Trigger { case click, rightClick }

    let trigger: Trigger
    var makeMenu: (() -> NSMenu)?

    init(opensOn trigger: Trigger) {
        self.trigger = trigger
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    static func opens(_ trigger: Trigger, type: NSEvent.EventType?, control: Bool) -> Bool {
        switch trigger {
        case .click: type == .leftMouseDown
        case .rightClick: type == .rightMouseDown || (type == .leftMouseDown && control)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let event = NSApp.currentEvent
        let opens = Self.opens(trigger, type: event?.type, control: event?.modifierFlags.contains(.control) ?? false)
        return opens ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// AppKit asks for this on a right-click or ⌃-click.
    override func menu(for event: NSEvent) -> NSMenu? { trigger == .rightClick ? makeMenu?() : nil }

    override func mouseDown(with event: NSEvent) {
        guard trigger == .click else { return super.mouseDown(with: event) }
        makeMenu?().popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
    }
}
