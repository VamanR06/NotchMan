import Foundation
import Testing
@testable import NotchKit
@testable import NotchEngine

@MainActor @Suite(.serialized) struct VoiceSessionTests {
    private final class Log {
        var ran: [String] = []
        var shown: [String] = []
        var spoken: [String] = []
    }

    private func session(_ log: Log, apps: [InstalledApps.App] = []) -> VoiceSession {
        let session = VoiceSession()
        session.commands = { text in
            NotchCommands(fallbacks: [
                CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars", kind: "Claude",
                            answer: { progress in
                                progress("Turning")
                                log.ran.append("do:" + text)
                                return "Dark mode is on."
                            }),
                CommandItem(id: VoiceRouting.chatGPTRow, title: "ChatGPT", symbol: "bubble.left", kind: "Chat",
                            revealsApp: "chat") { log.ran.append("chatgpt:" + text) },
            ])
        }
        session.pending = { [] }
        session.findApp = { InstalledApps.best($0, in: apps) }
        session.openApp = { log.ran.append("open:" + $0.name) }
        session.quitApp = { log.ran.append("quit:" + $0.name); return true }
        session.jev = { _, _ in nil }
        session.speak = { log.spoken.append($0) }
        session.present = { presentation in
            switch presentation {
            case .badge(let transient): log.shown.append("badge:" + (transient.text ?? ""))
            case .panel: log.shown.append("panel")
            case .reveal(let app): log.shown.append("reveal:" + app)
            }
        }
        return session
    }

    private let apps = [InstalledApps.App(name: "Spotify", url: URL(fileURLWithPath: "/Applications/Spotify.app")),
                        InstalledApps.App(name: "Google Chrome", url: URL(fileURLWithPath: "/Applications/Google Chrome.app"))]

    @Test func openingAnAppIsInstantAndJustABadge() {
        let log = Log()
        let session = session(log, apps: apps)
        session.handle("Open Spotify.")
        #expect(log.ran == ["open:Spotify"])
        #expect(log.shown == ["badge:Spotify"], "no panel, no Claude")
        session.handle("quit chrome")
        #expect(log.ran.last == "quit:Google Chrome")
    }

    @Test func anUnknownAppGoesToDoIt() async throws {
        let log = Log()
        let session = session(log, apps: apps)
        session.handle("open my resume")
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.shown == ["panel"])
        #expect(log.ran == ["do:open my resume"])
        #expect(session.reply == "Dark mode is on.")
        #expect(log.spoken == ["Dark mode is on."], "the reply is read out")
    }

    @Test func aTaskHiddenByClickingAwayComesBackWhenYouReopen() async throws {
        let log = Log()
        let session = session(log)
        let release = AsyncStream<Void>.makeStream()
        session.commands = { _ in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { progress in
                progress("Reading Trello")
                for await _ in release.stream { break }
                return "Moved it to Doing."
            })])
        }
        session.handle("move the top card to doing")
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.status == "Reading Trello")
        session.continueInBackground()  // clicked outside
        #expect(session.showsOnReopen, "still working: reopening shows it")
        session.cameBack()
        #expect(!session.showsOnReopen)
        session.continueInBackground()
        release.continuation.yield()
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.shown.last == "badge:Moved it to Doing.", "a badge says it's done")
        #expect(log.spoken == ["Moved it to Doing."])
        #expect(session.showsOnReopen, "finished unseen: reopening shows the result")
        session.cameBack()
        #expect(!session.showsOnReopen)
        #expect(session.reply == "Moved it to Doing.")
    }

    @Test func eachToolCallIsAStepAndTheAnswerOutlastsAClickAway() async throws {
        let log = Log()
        let session = session(log)
        session.commands = { _ in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { progress in
                progress("Thinking")
                progress(ToolStep(title: "Reading Trello", detail: "trelloReadBoard(boardId: 1)", index: 1).encoded)
                progress(ToolStep(title: "Reading Trello", detail: "trelloReadCard(cardId: 2)", index: 2).encoded)
                progress(ToolStep(title: "Updating Trello", detail: "trelloWriteCard(cardId: 2)", index: 3).encoded)
                return "Moved it."
            })])
        }
        session.handle("move the top card to done")
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.steps.map(\.title) == ["Reading Trello", "Reading Trello", "Updating Trello"],
                "the same kind of call twice is two steps")
        #expect(session.steps.first?.detail == "trelloReadBoard(boardId: 1)")
        #expect(session.status == "Updating Trello", "the status line is just the words")
        #expect(session.hasResult)
        // It listens a moment for a follow-up; clicking away stops that but keeps the answer.
        session.listenForFollowUp()
        #expect(session.hasResult, "listening after an answer still has the answer on screen")
        session.stopFollowingUp()
        #expect(session.phase == .answered)
        #expect(session.reply == "Moved it.")
        session.startListening()
        #expect(session.steps.isEmpty, "a new request starts a new list")
    }

    @Test func itReadsTheReplyOutAsItArrives() async throws {
        let log = Log()
        let session = session(log)
        var said: [String] = []
        var begun = 0
        session.beginSpeaking = { begun += 1 }
        session.speakSentence = { said.append($0) }
        let next = AsyncStream<Void>.makeStream()
        session.commands = { _ in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { progress in
                progress(ToolStep.reply("Let me look.").encoded)
                progress(ToolStep(title: "Searching the web", index: 1).encoded)
                progress(ToolStep.reply("It's sunny today. Take").encoded)
                for await _ in next.stream { break }
                progress(ToolStep.reply("It's sunny today. Take sunglasses. And water").encoded)
                return "It's sunny today. Take sunglasses. And water."
            })])
        }
        session.handle("what's the weather")
        try await Task.sleep(for: .milliseconds(50))
        #expect(said == ["It's sunny today."], "a sentence is said as soon as it's finished, before the rest arrives")
        #expect(session.reply == "It's sunny today. Take", "and the reply shows as it's written")
        #expect(session.phase == .working)
        next.continuation.yield()
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(said == ["It's sunny today.", "Take sunglasses.", "And water."])
        #expect(begun == 1)
        #expect(log.spoken.isEmpty, "not read out a second time at the end")
    }

    @Test func quietingItStopsTheRestOfTheReply() async throws {
        let log = Log()
        let session = session(log)
        var said: [String] = []
        session.beginSpeaking = {}
        session.speakSentence = { said.append($0) }
        let next = AsyncStream<Void>.makeStream()
        session.commands = { _ in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { progress in
                progress(ToolStep.reply("One. Two").encoded)
                for await _ in next.stream { break }
                return "One. Two. Three."
            })])
        }
        session.handle("count")
        try await Task.sleep(for: .milliseconds(50))
        session.mute()  // clicked elsewhere
        next.continuation.yield()
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(said == ["One."])
        #expect(log.spoken.isEmpty)
        #expect(session.reply == "One. Two. Three.", "the answer still shows")
    }

    @Test func aQuestionBackIsAnsweredByVoiceAndGoesBackToDoIt() async throws {
        let log = Log()
        let session = session(log)
        var answers = ["Which card do you mean, Deploy or Sentry?", "Moved Deploy to Doing."]
        var asked: [String] = []
        session.commands = { text in
            NotchCommands(fallbacks: [CommandItem(id: VoiceRouting.doItRow, title: "Do it", symbol: "wand.and.stars",
                                                  kind: "Claude", answer: { _ in
                asked.append(text)
                return answers.removeFirst()
            })])
        }
        var listened = 0
        session.onFollowUp = { listened += 1 }
        session.handle("move the top card to doing")
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.followUp == .doIt)
        #expect(listened == 1, "it listens for the answer")
        session.listenForFollowUp()
        #expect(session.phase == .listening)
        #expect(session.question == "Which card do you mean, Deploy or Sentry?")
        session.answerFollowUp("yes the first one")
        for _ in 0..<100 where session.reply.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked == ["move the top card to doing", "yes the first one"], "the answer isn't routed as a yes")
        #expect(session.reply == "Moved Deploy to Doing.")
        #expect(session.followUp == .conversation, "an answer that isn't a question: carry on if you like")
        #expect(listened == 2)
    }

    @Test func carryingOnAfterAnAnswerGoesThroughTheRules() async throws {
        let log = Log()
        let session = session(log, apps: apps)
        session.handle("turn on dark mode")
        for _ in 0..<100 where session.phase != .answered { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.followUp == .conversation)
        session.listenForFollowUp()
        session.answerFollowUp("open Spotify")
        #expect(log.ran.last == "open:Spotify", "a new request, handled the usual way")
    }

    @Test func noAnswerKeepsShowingTheQuestion() {
        let session = session(Log())
        session.show(result: "Which list?")
        session.chatAsked(service: "chatgpt", "Which list?")
        session.listenForFollowUp()
        session.stopWaitingForFollowUp()
        #expect(session.phase == .answered)
        #expect(session.reply == "Which list?")
        #expect(session.followUp == nil)
    }

    @Test func aChatGoesToItsTab() {
        let log = Log()
        let session = session(log)
        session.handle("hey chat what's new")
        #expect(log.ran == ["chatgpt:What's new"])
        #expect(log.shown == ["reveal:chat"])
    }

    @Test func aYesWithNothingWaitingIsJustABadge() {
        let log = Log()
        let session = session(log)
        session.handle("yes")
        #expect(log.shown == ["badge:Nothing is waiting for an answer."])
    }
}

@MainActor @Suite struct EchoTests {
    @Test func itsOwnWordsAreNotYou() {
        let said = "Subtract 7 from both sides to get 3x equals 24, then divide by 3, so x equals 8. Want another one?"
        #expect(NotchEngine.isEcho("divide by 3 so x equals 8", of: said))
        #expect(NotchEngine.isEcho("want another one", of: said))
        #expect(!NotchEngine.isEcho("why do you subtract first", of: said), "a real follow-up")
        #expect(!NotchEngine.isEcho("yes", of: said), "too short to call an echo")
    }
}

@Suite struct InstalledAppsTests {
    private let apps = ["Spotify", "Google Chrome", "Visual Studio Code", "Notes", "Notion", "Safari", "System Settings"]
        .map { InstalledApps.App(name: $0, url: URL(fileURLWithPath: "/Applications/\($0).app")) }

    @Test func findsAppsTheWayYouSayThem() {
        #expect(InstalledApps.best("spotify", in: apps)?.name == "Spotify")
        #expect(InstalledApps.best("chrome", in: apps)?.name == "Google Chrome")
        #expect(InstalledApps.best("vs code", in: apps)?.name == "Visual Studio Code")
        #expect(InstalledApps.best("notes", in: apps)?.name == "Notes")
        #expect(InstalledApps.best("notion", in: apps)?.name == "Notion")
        #expect(InstalledApps.best("spotfy", in: apps)?.name == "Spotify", "a near miss")
        #expect(InstalledApps.best("settings", in: apps)?.name == "System Settings")
        #expect(InstalledApps.best("my resume", in: apps) == nil)
    }
}

@Suite struct HoldToTalkTests {
    @Test func aTapTogglesTheBar() {
        var hold = HoldToTalk()
        let pressed = hold.press()
        let released = hold.release()
        let stray = hold.release()
        #expect(pressed)
        #expect(released == .toggleBar)
        #expect(stray == .none, "a stray release does nothing")
    }

    @Test func holdingTalksUntilRelease() {
        var hold = HoldToTalk()
        let first = hold.press()
        let repeated = hold.press()
        let held = hold.held()
        let heldAgain = hold.held()
        let released = hold.release()
        #expect(first)
        #expect(!repeated, "key repeats are ignored")
        #expect(held == .startTalking)
        #expect(heldAgain == .none, "only once")
        #expect(released == .finishTalking)
        #expect(!hold.isDown && !hold.isTalking)
    }

    @Test func theHoldTimerAfterReleaseDoesNothing() {
        var hold = HoldToTalk()
        _ = hold.press()
        let released = hold.release()
        let late = hold.held()
        #expect(released == .toggleBar)
        #expect(late == .none)
    }
}

