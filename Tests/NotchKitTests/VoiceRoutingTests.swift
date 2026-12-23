import Foundation
import Testing
@testable import NotchKit

@MainActor @Suite struct VoiceRoutingTests {
    private func pending(_ id: String, project: String, summary: String = "osascript -e 'tell app \"Music\" to play'",
                         risk: String? = nil) -> PendingDecision {
        PendingDecision(id: id, action: "Run command", summary: summary, project: project, risk: risk) { _ in }
    }

    @Test func prefixesPickWhoHandlesIt() {
        #expect(VoiceRouting.route("Hey chat, add a card to Trello", pending: [])
                == .row(VoiceRouting.chatGPTRow, text: "Add a card to Trello"))
        #expect(VoiceRouting.route("ChatGPT: what's on my board?", pending: [])
                == .row(VoiceRouting.chatGPTRow, text: "What's on my board?"))
        #expect(VoiceRouting.route("ask Claude why is the sky blue", pending: [])
                == .row(VoiceRouting.askClaudeRow, text: "Why is the sky blue"))
        #expect(VoiceRouting.route("Start an agent to fix the tests in NotchMan", pending: [])
                == .row(VoiceRouting.agentRow, text: "Fix the tests in NotchMan"))
    }

    @Test func mentioningAChatGPTConnectorGoesToChatGPT() {
        #expect(VoiceRouting.route("Can you tell me what's next on my coachbot Trello?", pending: [], chatGPTTopics: ["Trello"])
                == .row(VoiceRouting.chatGPTRow, text: "Can you tell me what's next on my coachbot Trello?"))
        #expect(VoiceRouting.route("open my Trello board", pending: [], chatGPTTopics: ["Trello", "Linear"])
                == .row(VoiceRouting.chatGPTRow, text: "open my Trello board"))
        #expect(VoiceRouting.route("what's on my trellos", pending: [], chatGPTTopics: ["Trello"])
                == .row(VoiceRouting.doItRow, text: "what's on my trellos"), "whole words only")
        #expect(VoiceRouting.route("what's on my Trello board", pending: [], chatGPTTopics: [])
                == .row(VoiceRouting.doItRow, text: "what's on my Trello board"))
    }

    @Test func chatGPTNamedAnywhereGoesThere() {
        #expect(VoiceRouting.route("Find the resume I made on chat", pending: [])
                == .row(VoiceRouting.chatGPTRow, text: "Find the resume I made on chat"))
        #expect(VoiceRouting.route("what did ChatGPT say about my essay", pending: [])
                == .row(VoiceRouting.chatGPTRow, text: "what did ChatGPT say about my essay"))
        #expect(VoiceRouting.route("chat with mom on facetime", pending: [])
                == .row(VoiceRouting.doItRow, text: "chat with mom on facetime"), "just the word chat isn't ChatGPT")
    }

    @Test func openAndQuitApps() {
        #expect(VoiceRouting.route("Open Spotify.", pending: []) == .app(name: "spotify", open: true, text: "Open Spotify."))
        #expect(VoiceRouting.route("launch the VS Code app", pending: [])
                == .app(name: "vs code", open: true, text: "launch the VS Code app"))
        #expect(VoiceRouting.route("quit Slack", pending: []) == .app(name: "slack", open: false, text: "quit Slack"))
        #expect(VoiceRouting.route("open Safari and go to Trello", pending: [])
                == .row(VoiceRouting.doItRow, text: "open Safari and go to Trello"))
        #expect(VoiceRouting.route("open the resume I downloaded yesterday", pending: [])
                == .row(VoiceRouting.doItRow, text: "open the resume I downloaded yesterday"), "too long for an app name")
    }

    @Test func anythingElseIsDoIt() {
        #expect(VoiceRouting.route("Turn on dark mode.", pending: []) == .row(VoiceRouting.doItRow, text: "Turn on dark mode."))
        #expect(VoiceRouting.route("chatty people annoy me", pending: []) == .row(VoiceRouting.doItRow, text: "chatty people annoy me"),
                "a prefix is whole words")
        #expect(VoiceRouting.route("  ", pending: []) == .message("Didn't catch that."))
        if case .message = VoiceRouting.route("hey chat", pending: []) {} else { Issue.record("a bare prefix asks for more") }
    }

    @Test func yesAndNoAnswerTheOneWaiting() {
        let one = [pending("a", project: "orbit")]
        #expect(VoiceRouting.route("Yes.", pending: one) == .decide(id: "a", answer: .allow))
        #expect(VoiceRouting.route("go ahead", pending: one) == .decide(id: "a", answer: .allow))
        #expect(VoiceRouting.route("Nope", pending: one) == .decide(id: "a", answer: .deny))
        if case .message = VoiceRouting.route("yes", pending: []) {} else { Issue.record("nothing waiting") }
    }

    @Test func severalWaitingNeedAProject() {
        let two = [pending("a", project: "orbit"), pending("b", project: "bus-tracker")]
        if case .message = VoiceRouting.route("yes", pending: two) {} else { Issue.record("which one?") }
        #expect(VoiceRouting.route("approve bus tracker", pending: two) == .decide(id: "b", answer: .allow))
        #expect(VoiceRouting.route("deny orbit", pending: two) == .decide(id: "a", answer: .deny))
    }

    @Test func aBareYesDoesNotPassRiskyCommands() {
        let risky = [pending("a", project: "orbit", summary: "git push origin main")]
        if case .message = VoiceRouting.route("yes", pending: risky) {} else { Issue.record("bare yes must not allow a push") }
        #expect(VoiceRouting.route("approve orbit", pending: risky) == .decide(id: "a", answer: .allow), "naming it is fine")
        #expect(VoiceRouting.route("no", pending: risky) == .decide(id: "a", answer: .deny), "no is always fine")
        let flagged = [pending("a", project: "orbit", summary: "ls", risk: "runs as administrator")]
        if case .message = VoiceRouting.route("yes", pending: flagged) {} else { Issue.record("flagged risk") }
    }

    @Test func riskyCommands() {
        for command in ["rm -rf build", "sudo pmset sleepnow", "git push", "git reset --hard", "brew install ffmpeg",
                        "npm i -g x", "pip install requests"] {
            #expect(VoiceRouting.isRiskyCommand(command), "\(command)")
        }
        for command in ["open -a Safari", "osascript -e 'set volume 5'", "shortcuts run Focus", "ls ~/Downloads"] {
            #expect(!VoiceRouting.isRiskyCommand(command), "\(command)")
        }
    }
}

@Suite struct WakeWordTests {
    @Test func startsWithTheName() {
        #expect(WakeWord.strip("Scott, open Spotify.", name: "Scott") == "Open Spotify.")
        #expect(WakeWord.strip("Hey Scott what's next on my Trello?", name: "Scott") == "What's next on my Trello?")
        #expect(WakeWord.strip("Scot open notes", name: "Scott") == "Open notes", "a near miss")
        #expect(WakeWord.strip("Scotty, stop", name: "Scott") == "Stop")
        #expect(WakeWord.strip("Scott.", name: "Scott") == "", "the name alone: wait for the request")
    }

    @Test func ignoresEverythingElse() {
        #expect(WakeWord.strip("I told Scott to open Spotify", name: "Scott") == nil, "only at the start")
        #expect(WakeWord.strip("Okay so that should work. Hey Scott, open Spotify.", name: "Scott") == "Open Spotify.")
        #expect(WakeWord.request(in: "Hey Scott, text Scott that I'm late", name: "Scott") == "Text Scott that I'm late")
        for misheard in ["Face got open Spotify", "Pay Scott open Spotify", "PScot open Spotify", "Hey Stark open Spotify",
                         "Hey scan open Spotify", "A Scott open Spotify"] {
            #expect(WakeWord.strip(misheard, name: "Scott") == "Open Spotify", "\(misheard)")
        }
        #expect(WakeWord.strip("Скот.", name: "Scott") == "")
        #expect(WakeWord.strip("Face got open Spotify", name: "Jarvis") == nil, "another name's mishearings")
        #expect(WakeWord.strip("Scotland is cold", name: "Scott") == nil)
        #expect(WakeWord.strip("spot the difference", name: "Scott") == nil)
        #expect(WakeWord.strip("", name: "Scott") == nil)
        for other in ["Start.", "Stop.", "It's good.", "He's got a new car", "I got open tabs", "A slot opened up",
                      "Hey, so I was thinking", "Hey stop that", "Hey, sorry I'm late", "Hey some people", "Pay the rent",
                      "In that case Scott is right", "The mascot is here", "Face it", "Hey"] {
            #expect(WakeWord.strip(other, name: "Scott") == nil, "\(other)")
        }
    }

    @Test func heardOverItsOwnVoice() {
        #expect(WakeWord.after("dark mode is on now Scott open notes", name: "Scott") == "Open notes")
        #expect(WakeWord.after("the weather is nice hey Scott", name: "Scott") == "")
        #expect(WakeWord.after("the weather is nice today", name: "Scott") == nil)
    }

    @Test func stopWords() {
        #expect(WakeWord.isStop("Stop."))
        #expect(WakeWord.isStop("never mind"))
        #expect(!WakeWord.isStop("stop the music"))
    }
}

@Suite struct SpokenTextTests {
    @Test func dropsCodeMarkdownAndLinks() {
        let reply = """
            ## Done
            I turned on **dark mode** with `osascript`. See [the docs](https://example.com) for more.

            ```bash
            osascript -e 'tell app "System Events" to …'
            ```
            Anything else?
            """
        #expect(SpokenText.summary(reply, sentences: 2) == "Done I turned on dark mode with . See the docs for more.")
        #expect(SpokenText.summary(reply) == "Done I turned on dark mode with . See the docs for more. Anything else?", "the whole reply, cleaned")
    }

    @Test func keepsTheFirstSentences() {
        #expect(SpokenText.summary("One. Two! Three? Four.", sentences: 2) == "One. Two!")
        #expect(SpokenText.summary("One. Two! Three? Four.") == "One. Two! Three? Four.")
        #expect(SpokenText.ending("One. Two! Three? Four.") == "Three? Four.")
        #expect(SpokenText.summary("One. Two. Three.", sentences: 1) == "One.")
        #expect(SpokenText.summary("") == "")
    }
}

@Suite struct VocabularyFixTests {
    @Test func snapsMisheardNames() {
        let names = ["NotchMan", "bus-tracker", "JobManager", "Resumes"]
        #expect(VocabularyFix.correct("open notch man", names: names) == "open NotchMan")
        #expect(VocabularyFix.correct("approve bus trucker", names: names) == "approve bus-tracker")
        #expect(VocabularyFix.correct("fix the job manager tests.", names: names) == "fix the JobManager tests.")
    }

    @Test func leavesOrdinaryWordsAlone() {
        let names = ["NotchMan", "Resumes"]
        #expect(VocabularyFix.correct("turn on dark mode", names: names) == "turn on dark mode")
        #expect(VocabularyFix.correct("he resumed playing", names: names) == "he resumed playing")
    }
}
