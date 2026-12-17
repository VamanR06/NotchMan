import Foundation
import Testing
import NotchKit
@testable import NotchEngine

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

@MainActor @Suite(.serialized) struct VoiceBarTests {
    private final class Ran {
        var ids: [String] = []
        var resolved: [(String, PendingDecision.Answer)] = []
    }

    private func bar(_ ran: Ran) -> CommandBarModel {
        let bar = CommandBarModel()
        bar.debounce = .zero
        bar.commands = { text in
            guard !text.isEmpty else { return .none }
            return NotchCommands(fallbacks: [
                CommandItem(id: VoiceRouting.doItRow, title: "Do it: \(text)", symbol: "wand.and.stars", kind: "Claude") {
                    ran.ids.append("do:" + text)
                },
                CommandItem(id: VoiceRouting.chatGPTRow, title: "ChatGPT: \(text)", symbol: "bubble.left", kind: "Chat") {
                    ran.ids.append("chatgpt:" + text)
                },
                CommandItem(id: VoiceRouting.agentRow, title: "Agent: \(text)", symbol: "terminal", kind: "Claude",
                            needsConfirm: true) { ran.ids.append("agent:" + text) },
            ])
        }
        return bar
    }

    private func pending(_ ran: Ran, id: String = "r1", summary: String = "osascript -e 'set volume 3'") -> PendingDecision {
        PendingDecision(id: id, action: "Run command", summary: summary, project: "vaman", fromCommandBar: true) { answer in
            ran.resolved.append((id, answer))
        }
    }

    @Test func aSpokenRequestRunsTheRowItsPrefixPicks() {
        let ran = Ran()
        let bar = bar(ran)
        bar.startVoice()
        #expect(bar.voice == .listening)
        bar.submitVoice("Hey chat, add call recruiter to Trello", pending: [])
        #expect(ran.ids == ["chatgpt:Add call recruiter to Trello"])
        #expect(bar.voice == .idle)
        bar.submitVoice("turn on dark mode", pending: [])
        #expect(ran.ids.last == "do:turn on dark mode")
    }

    @Test func somethingThatRanElsewhereSaysSoAndKeepsTheNotchOpen() {
        let ran = Ran()
        let bar = bar(ran)
        var closedNotch = false
        bar.onRun = { appID in if appID == nil && !bar.runningVoice { closedNotch = true } }
        bar.submitVoice("hey chat what's new", pending: [])
        #expect(ran.ids == ["chatgpt:What's new"])
        #expect(!closedNotch, "a spoken request leaves the notch open")
        #expect(bar.notice == "Done: ChatGPT: What's new")
        #expect(!bar.runningVoice)
    }

    @Test func startingAnAgentStillWaitsForReturn() {
        let ran = Ran()
        let bar = bar(ran)
        bar.submitVoice("start an agent to fix the tests", pending: [])
        #expect(ran.ids.isEmpty)
        #expect(bar.confirming == "item:" + VoiceRouting.agentRow)
        bar.runSelected()
        #expect(ran.ids == ["agent:Fix the tests"])
    }

    @Test func yesAnswersWhatsWaiting() {
        let ran = Ran()
        let bar = bar(ran)
        bar.submitVoice("Yes.", pending: [pending(ran)])
        #expect(ran.resolved.map(\.0) == ["r1"])
        #expect(bar.notice?.hasPrefix("Allowed:") == true)
        #expect(ran.ids.isEmpty, "nothing else runs")
    }

    @Test func aBareYesForSomethingRiskyOnlyExplains() {
        let ran = Ran()
        let bar = bar(ran)
        bar.submitVoice("yes", pending: [pending(ran, summary: "sudo rm -rf /tmp/x")])
        #expect(ran.resolved.isEmpty)
        #expect(bar.notice != nil)
    }
}
