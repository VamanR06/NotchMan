import Foundation
import Testing
@testable import NotchKit
@testable import NotchEngine

@MainActor @Suite(.serialized) struct VoiceAgentsTests {
    private final class Log {
        var asked: [String] = []
        var spoken: [String] = []
        var didIt: [String] = []
        var stopped: [String] = []
        var answer: CheckedContinuation<String, Never>?
        var sessions = [SpokenSession(id: "1", name: "bus-tracker", project: "bus-tracker", phase: .working)]
    }

    private func session(_ log: Log, waits: Bool = false) -> VoiceSession {
        let session = VoiceSession()
        session.commands = { text in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { _ in log.didIt.append(text); return "Done." })])
        }
        session.pending = { [] }
        session.findApp = { _ in nil }
        session.jev = { _, _ in nil }
        session.present = { _ in }
        session.speak = { log.spoken.append($0) }
        session.sessions = { log.sessions }
        session.askSession = { id, text in
            log.asked.append(id + ":" + text)
            return waits ? await withCheckedContinuation { log.answer = $0 } : "Tests pass."
        }
        session.interruptSession = { log.stopped.append($0) }
        return session
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func switchTalkAndGoBack() async throws {
        let log = Log()
        let session = session(log)
        session.handle("switch to bus tracker")
        #expect(session.focused?.id == "1")
        #expect(session.followUp == .conversation, "it listens for what to tell it")

        session.answerFollowUp("run the tests")
        try await wait { session.phase == .answered }
        #expect(log.asked == ["1:run the tests"])
        #expect(log.spoken.last == "Tests pass.")
        #expect(session.followUp == .conversation, "keep talking")

        session.handle("go back")
        #expect(session.focused == nil)
        session.handle("turn on dark mode")
        try await wait { !log.didIt.isEmpty }
        #expect(log.asked.count == 1)
    }

    @Test func stoppingOneByName() async throws {
        let log = Log()
        let session = session(log)
        session.handle("stop bus tracker")
        try await wait { log.stopped == ["1"] }
        #expect(log.asked.isEmpty && log.didIt.isEmpty)
    }

    @Test func aSessionThatsGoneDoesntPassYourWordsOn() async throws {
        let log = Log()
        let session = session(log)
        session.handle("switch to bus tracker")
        log.sessions = []
        session.handle("delete the old branch")
        #expect(session.focused == nil)
        #expect(log.didIt.isEmpty, "it was meant for the session")
        #expect(log.spoken.last?.contains("isn't there") == true)
    }

    @Test func movingOnKeepsTheAnswerForLater() async throws {
        let log = Log()
        let session = session(log, waits: true)
        let before = SpokenSessions.shared.announce
        defer { SpokenSessions.shared.announce = before }
        var announced: [String] = []
        SpokenSessions.shared.announce = { announced.append($0.line) }
        session.handle("switch to bus tracker")
        session.handle("run the tests")
        try await wait { log.answer != nil }
        session.startListening()
        log.answer?.resume(returning: "All 40 pass.")
        try await wait { !announced.isEmpty }
        #expect(announced == ["bus-tracker says: All 40 pass."])
        #expect(session.phase == .listening, "you aren't cut off")
    }

    // MARK: - Updates

    private func update(_ kind: SpokenUpdate.Kind, _ who: String, _ line: String = "", current: Bool = true) -> SpokenUpdate {
        SpokenUpdate(kind: kind, sessionID: who, who: who, line: line.isEmpty ? "\(who) is done." : line) { current }
    }

    @Test func severalAreOneSentence() {
        #expect(SpokenUpdates.sentence([update(.done, "a"), update(.asks, "orbit", "orbit wants to push to git.")])
                == "orbit wants to push to git. a is done.")
        #expect(SpokenUpdates.sentence([update(.asks, "a"), update(.asks, "b"), update(.asks, "c"), update(.asks, "a")])
                == "a, b and c need you.")
        #expect(SpokenUpdates.sentence([update(.done, "a"), update(.asks, "a", "a needs you.")]) == "a needs you.")
    }

    @Test func updatesWaitForQuietAndDontGoStale() {
        let updates = SpokenUpdates()
        var said: [String] = []
        var busy = true
        updates.say = { said.append($0) }
        updates.isBusy = { _ in busy }
        let start = Date()
        updates.add(update(.done, "a"), now: start)
        updates.flush(now: start + 1)
        updates.flush(now: start + 10)
        #expect(said.isEmpty, "you're talking")
        busy = false
        updates.add(update(.asks, "b", "b needs you.", current: false), now: start + 10)
        updates.flush(now: start + 13)
        #expect(said == ["a is done."], "b was answered already")

        busy = true
        updates.add(update(.done, "c"), now: start + 20)
        updates.add(update(.reply, "d", "d says: yes."), now: start + 20)
        updates.flush(now: start + 90)
        busy = false
        updates.flush(now: start + 91)
        #expect(said.last == "d says: yes.", "old news is dropped, an answer isn't")
    }
}
