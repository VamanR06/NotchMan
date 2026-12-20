import AppKit
import SwiftUI
import Testing
import NotchKit
@testable import NotchEngine

@MainActor @Observable
private final class DockApp: NotchApp {
    let id: String
    let name: String
    let iconSystemName = "circle"
    let expandedWidth: CGFloat

    init(_ id: String, width: CGFloat = 620) {
        self.id = id
        self.name = id
        self.expandedWidth = width
    }

    func activate(context: NotchContext) {}
    func makeExpandedView() -> AnyView { AnyView(EmptyView()) }
}

@MainActor @Suite struct DockTests {
    private let geometry = NotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        notchSize: CGSize(width: 185, height: 32), centerX: 756, hasNotch: true)

    private let ids = (1...8).map { "app\($0)" }

    @Test func everythingShowsWhenItFits() {
        let slots = NotchViewModel.dockSlots(apps: ["a", "b", "c", "d", "e"], recents: ["d"], selected: "c", count: 3)
        #expect(slots.shown == ["a", "b", "c", "d", "e"])
        #expect(!slots.overflow)
    }

    @Test func theFirstAppThenTheMostRecentThenAllApps() {
        let slots = NotchViewModel.dockSlots(apps: ids, recents: ["app6", "app1", "app3", "app8", "app2"],
                                             selected: "app6", count: 3)
        #expect(slots.shown == ["app1", "app6", "app3", "app8"])
        #expect(slots.overflow)
    }

    @Test func withFewRecentsTheRestFillInDockOrder() {
        let slots = NotchViewModel.dockSlots(apps: ids, recents: ["app5"], selected: "app5", count: 3)
        #expect(slots.shown == ["app1", "app5", "app2", "app3"])
    }

    @Test func aHiddenSelectedAppTakesTheLastRecentSlot() {
        let slots = NotchViewModel.dockSlots(apps: ids, recents: ["app2", "app3", "app4"], selected: "app7", count: 3)
        #expect(slots.shown == ["app1", "app2", "app3", "app7"])
    }

    @Test func theSameCountForEveryAppAndItStaysPutWhileOpen() {
        UserDefaults.standard.removeObject(forKey: NotchViewModel.recentAppsKey)
        let apps = [DockApp("app1", width: 720)] + (2...8).map { DockApp("app\($0)", width: $0 == 5 ? 560 : 620) }
        let model = NotchViewModel(apps: apps, geometry: geometry)
        model.select("app6")
        model.select("app4")
        model.expand()
        #expect(model.dockApps.shown.map(\.id) == ["app1", "app4", "app6", "app2"])
        model.select("app5")
        // Narrower app, same number of icons; the order doesn't jump while open, and app5 shows as it's selected.
        #expect(model.dockApps.shown.map(\.id) == ["app1", "app4", "app6", "app5"])
        model.collapse()
        model.expand()
        #expect(model.dockApps.shown.map(\.id) == ["app1", "app5", "app4", "app6"])
        UserDefaults.standard.removeObject(forKey: NotchViewModel.recentAppsKey)
    }

    @Test func eightAppsNoLongerRunUnderTheNotch() {
        let apps = (1...8).map { DockApp("app\($0)") }
        let model = NotchViewModel(apps: apps, geometry: geometry)
        model.expand()
        let dock = model.dockApps
        #expect(dock.overflow)
        let slots = CGFloat(dock.shown.count + 1)
        let rowWidth = slots * model.dockItemWidth + (slots - 1) * model.dockSpacing
        #expect(rowWidth <= model.expandedWingWidth)
    }

    @Test func choosingAnAppClosesAllAppsAndSoDoesClosingTheNotch() {
        let model = NotchViewModel(apps: (1...8).map { DockApp("app\($0)") }, geometry: geometry)
        model.expand()
        model.toggleLauncher()
        #expect(model.isLauncherOpen)
        model.select("app7")
        #expect(!model.isLauncherOpen)
        #expect(model.dockApps.shown.map(\.id).contains("app7"))
        model.toggleLauncher()
        model.collapse()
        #expect(!model.isLauncherOpen)
    }
}
