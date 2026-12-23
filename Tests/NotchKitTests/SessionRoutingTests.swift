import Testing
@testable import NotchKit

@MainActor @Suite struct SessionRoutingTests {
    private let bus = SpokenSession(id: "1", name: "bus-tracker", project: "bus-tracker", phase: .working)
    private let orbit = SpokenSession(id: "2", name: "Fix the login page so it stops crashing", project: "orbit", phase: .idle)
    private let window = SpokenSession(id: "3", name: "deploys", project: "deploys", phase: .working, canTalk: false)
    private var all: [SpokenSession] { [bus, orbit, window] }

    private func route(_ text: String, focused: SpokenSession? = nil, pending: Bool = false,
                       app: String? = nil) -> SessionRouting.Command? {
        SessionRouting.route(text, sessions: all, focused: focused, answersPending: pending, wakeName: "Scott") { $0 == app }
    }

    @Test func switchingNamesASession() {
        #expect(route("Switch to bus tracker.") == .focus(bus))
        #expect(route("talk to the orbit session") == .focus(orbit), "by its project")
        #expect(route("switch to bus tracer") == .focus(bus), "a near miss")
        #expect(route("switch to Spotify") == nil, "not a session: the app rule has it")
        #expect(route("open bus tracker") == nil)
        if case .message = route("switch to deploys") {} else { Issue.record("a terminal window can't be reached") }
    }

    @Test func anAppsOwnNameWinsOverANearMiss() {
        #expect(route("switch to orbits", app: "orbits") == nil)
        #expect(route("switch to orbit", app: "orbit") == .focus(orbit), "the session's exact name")
    }

    @Test func stoppingNamesASessionThatsWorking() {
        #expect(route("stop bus tracker") == .stop(bus))
        #expect(route("Interrupt bus-tracker, please.") == .stop(bus))
        #expect(route("stop orbit") == .message("orbit isn't working on anything."))
        #expect(route("stop the music") == nil)
        #expect(route("stop") == nil, "with no session switched to, that's for whatever is talking")
        #expect(route("stop it", focused: bus) == .stop(bus))
        #expect(route("stop", focused: bus) == .stop(bus))
        if case .message = route("stop deploys") {} else { Issue.record("a terminal window can't be reached") }
    }

    @Test func onceSwitchedEverythingGoesThereUntilYouGoBack() {
        #expect(route("now add tests for it", focused: bus) == .tell(bus, "now add tests for it"))
        #expect(route("yes", focused: bus) == .tell(bus, "yes"))
        #expect(route("yes", focused: bus, pending: true) == nil, "a waiting request gets the yes")
        #expect(route("stop", focused: bus, pending: true) == nil)
        #expect(route("hey chat, what's the weather", focused: bus) == nil)
        #expect(route("open Spotify", focused: bus, app: "spotify") == nil)
        #expect(route("open the settings file", focused: bus) == .tell(bus, "open the settings file"))
        #expect(route("switch to orbit", focused: bus) == .focus(orbit))
        #expect(route("Go back.", focused: bus) == .home)
        #expect(route("back to Scott", focused: bus) == .home)
        #expect(route("go back") == nil)
    }
}
