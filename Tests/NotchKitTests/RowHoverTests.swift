import AppKit
import Testing
@testable import NotchKit

@MainActor @Suite struct RowHoverTests {
    @Test func highlightWaitsForTheMenuToClose() {
        let state = RowHoverState()
        state.pointer(inside: true, menuOpen: false)
        #expect(state.shown)
        // Moving onto the menu leaves the row.
        state.pointer(inside: false, menuOpen: true)
        #expect(state.shown)
        state.menuClosed()
        #expect(!state.shown)
    }

    @Test func rowUnderAnOpenMenuLightsUpOnlyAfterwards() {
        let state = RowHoverState()
        state.pointer(inside: true, menuOpen: true)
        #expect(!state.shown)
        state.menuClosed()
        #expect(state.shown)
    }

    @Test func menuTrackingFollowsAppKit() {
        let center = NotificationCenter()
        let menus = MenuTracking(center: center)
        #expect(!menus.isOpen)
        center.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        #expect(menus.isOpen)
        center.post(name: NSMenu.didEndTrackingNotification, object: nil)
        #expect(!menus.isOpen)
    }
}
