import AppKit
import SwiftUI

/// Whether one of NotchMan's menus is showing.
///
/// SwiftUI rebuilds an open context menu when the view it belongs to redraws, which closes any submenu. Things that
/// redraw a row on their own (its hover highlight, a clock tick) wait until the menu is gone.
@MainActor
public final class MenuTracking {
    public static let shared = MenuTracking()

    public private(set) var isOpen = false

    init(center: NotificationCenter = .default) {
        // AppKit posts these for the menu that was opened, not for its submenus.
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.isOpen = open }
            }
        }
    }
}

/// Where the pointer is, and what the row should show: the highlight stays as it was while a menu is open.
@MainActor
final class RowHoverState {
    private var inside = false
    private(set) var shown = false

    func pointer(inside: Bool, menuOpen: Bool) {
        self.inside = inside
        if !menuOpen { shown = inside }
    }

    func menuClosed() { shown = inside }
}

private struct RowHover: ViewModifier {
    @Binding var hovering: Bool
    @State private var state = RowHoverState()
    private let menus = MenuTracking.shared

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                state.pointer(inside: inside, menuOpen: menus.isOpen)
                update()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                state.menuClosed()
                update()
            }
    }

    private func update() {
        if hovering != state.shown { hovering = state.shown }
    }
}

public extension View {
    /// `onHover` for rows with a right-click menu: moving the pointer onto the menu doesn't redraw the row, which
    /// would close the submenu you're heading for.
    func onRowHover(_ hovering: Binding<Bool>) -> some View {
        modifier(RowHover(hovering: hovering))
    }
}
