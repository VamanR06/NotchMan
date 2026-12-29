import AppKit
import SwiftUI
import Testing
import NotchKit
@testable import NotchEngine

@MainActor @Observable
private final class PlainApp: NotchApp {
    let id: String
    let name: String
    let iconSystemName = "circle"

    init(_ id: String) {
        self.id = id
        self.name = id
    }

    func activate(context: NotchContext) {}
    func makeExpandedView() -> AnyView { AnyView(EmptyView()) }
}

/// A display connected while the selected app wasn't the first one crashed NotchMan: the new notch took on the app,
/// that saved the dock's recents, and any settings change makes the engine look at its notches again.
@MainActor @Suite(.serialized) struct DisplayChangeTests {
    private func model() -> NotchViewModel {
        NotchViewModel(apps: [PlainApp("today"), PlainApp("jobs")], geometry: NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            notchSize: CGSize(width: 185, height: 32), centerX: 756, hasNotch: true))
    }

    @Test func aNewDisplaysNotchDoesNotChangeSettings() {
        let notch = model()
        // Delivered as it's posted; other tests' changes come from other threads.
        nonisolated(unsafe) var changes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            if Thread.isMainThread { changes += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        notch.adopt(selectedAppID: "jobs", isPinned: false)
        #expect(notch.selectedAppID == "jobs")
        #expect(notch.recentAppIDs.first == "jobs")
        #expect(changes == 0)

        // Picking an app yourself is still saved.
        notch.selectedAppID = "today"
        #expect(changes > 0)
        #expect(UserDefaults.standard.stringArray(forKey: NotchViewModel.recentAppsKey)?.first == "today")
    }

    @Test func workThatAsksForItselfRunsOnceMoreAfterwards() {
        var waiting: [@MainActor () -> Void] = []
        let once = OneAtATime(later: { waiting.append($0) })
        var runs = 0
        var depth = 0
        func work() {
            depth += 1
            defer { depth -= 1 }
            #expect(depth == 1)
            runs += 1
            // The first run changes a setting twice; the follow-up finds nothing to do.
            if runs == 1 { once.run(work); once.run(work) }
        }
        once.run(work)
        #expect(runs == 1)
        #expect(waiting.count == 1)
        waiting.removeFirst()()
        #expect(runs == 2)
        #expect(waiting.isEmpty)
    }
}
