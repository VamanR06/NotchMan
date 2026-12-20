import Foundation
import NotchKit
import SwiftUI
import os

/// One spoken request, from listening to its result. Routing is fastest-first:
/// 1. rules: answers to what's waiting, "open/quit <app>", "hey chat …", "ask Claude …", "start an agent …";
/// 2. Jev (when connected), given at most `jevBudget` to map it onto one of NotchMan's own actions;
/// 3. Do it (Claude Code).
/// Quick results show as a small badge beside the closed notch; anything with an answer opens a minimal panel.
@MainActor @Observable
final class VoiceSession {
    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        /// The voice model isn't on this Mac yet.
        case needsModel
        case working
        case answered
        case failed(String)
    }

    /// How a result is shown.
    enum Presentation {
        /// A badge beside the closed notch.
        case badge(NotchTransient)
        /// The voice panel in the open notch.
        case panel
        /// That notch app, open.
        case reveal(String)
    }

    private(set) var phase: Phase = .idle
    /// What you said.
    private(set) var heard = ""
    /// The reply (streamed) or the result.
    private(set) var reply = ""
    /// Your words so far, while you're still talking.
    var live = ""
    /// What a task is doing right now ("Opening trello.com"), while it works.
    private(set) var status = ""
    /// Each tool call the task made, in order: what it was doing, and the call itself.
    private(set) var steps: [ToolStep] = []
    /// Something worth keeping on screen: a reply, an error, or a task still working (not just listening).
    var hasResult: Bool {
        switch phase {
        case .working, .answered, .failed: true
        // Listening for a follow-up: the answer it gave is still the thing on screen.
        case .listening, .transcribing: !question.isEmpty
        default: false
        }
    }
    /// You closed the notch while it was working: it carries on, and says when it's done (Esc cancels instead).
    private(set) var inBackground = false
    /// It finished while hidden and you haven't looked yet: opening the notch shows it.
    private(set) var unseenResult = false
    /// Opening the notch should show this request (it's still working, or finished out of sight).
    var showsOnReopen: Bool { inBackground || unseenResult }
    /// A quick result shown in the panel with this symbol ("Spotify" with the app icon).
    private(set) var resultSymbol: String?
    /// The microphone level for the waveform (the held key's recording, or the always-on listener).
    @ObservationIgnored var level: () -> Double = { 0 }
    /// An action Jev read that changes something: waits for Do it / Cancel in the panel.
    private(set) var proposal: (summary: String, run: () -> Void)?
    /// The reply is read out when it's done.
    private(set) var speaks = true

    @ObservationIgnored var commands: (String) -> NotchCommands = { _ in .none }
    @ObservationIgnored var pending: () -> [PendingDecision] = { PendingDecisions.shared.items }
    @ObservationIgnored var findApp: (String) -> InstalledApps.App? = { InstalledApps.shared.find($0) }
    @ObservationIgnored var openApp: (InstalledApps.App) -> Void = { app in Task { await InstalledApps.shared.open(app) } }
    @ObservationIgnored var quitApp: (InstalledApps.App) -> Bool = { InstalledApps.shared.quit($0) }
    /// Jev's reading of `text` among `actions`, or nil (not connected, unsure, too slow).
    @ObservationIgnored var jev: @MainActor (String, [CommandAction]) async -> (CommandInterpretation, CommandAction)? = VoiceSession.askJev
    @ObservationIgnored var present: (Presentation) -> Void = { _ in }
    @ObservationIgnored var speak: (String) -> Void = { NotchSpeech.shared.say(reply: $0) }
    /// Reading a reply out while it streams in: start, then each finished sentence.
    @ObservationIgnored var beginSpeaking: () -> Void = { NotchSpeech.shared.beginReply() }
    @ObservationIgnored var speakSentence: (String) -> Void = { NotchSpeech.shared.say(sentence: $0) }
    /// The message being read out as it arrives, how many of its sentences are queued, and how many in all.
    @ObservationIgnored private var streamed = (message: "", sentences: 0, total: 0)
    /// At most this many sentences are read out (as `SpokenText.summary` does).
    static let spokenSentences = 8

    /// You quieted it (a click elsewhere, ✕): nothing more of this reply is read out.
    func mute() { speaks = false }

    /// Queues the sentences of `reply` finished since last time. The last one counts only once it's `final`, since
    /// more of it may be coming. A reply that isn't a continuation of the last one (a new message after a tool
    /// call) starts its count again.
    private func feedSpeech(_ reply: String, final: Bool) {
        // Out of sight (you closed the notch while it worked): it's read out when it's done instead.
        guard speaks, !inBackground else { return }
        if !reply.hasPrefix(streamed.message) { streamed.sentences = 0 }
        streamed.message = reply
        var sentences: [String] = []
        reply.enumerateSubstrings(in: reply.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                sentences.append(sentence)
            }
        }
        let ready = final ? sentences.count : max(0, sentences.count - 1)
        guard ready > streamed.sentences else { return }
        for sentence in sentences[streamed.sentences..<ready] where streamed.total < Self.spokenSentences {
            if streamed.total == 0 { beginSpeaking() }
            speakSentence(sentence)
            streamed.total += 1
        }
        streamed.sentences = ready
    }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "voice")

    static let jevBudget: TimeInterval = 0.6

    func startListening() {
        cancel()
        followUp = nil
        question = ""
        heard = ""
        reply = ""
        live = ""
        status = ""
        steps = []
        resultSymbol = nil
        phase = .listening
    }

    /// The notch closed or you clicked elsewhere: stop listening for more, but keep the result on hand.
    func stopFollowingUp() {
        followUp = nil
        question = ""
        if phase == .listening || phase == .transcribing { phase = heard.isEmpty ? .idle : .answered }
    }

    /// Its panel is showing again: the result shows there, not as a badge.
    func cameBack() {
        inBackground = false
        unseenResult = false
    }

    /// The notch closed while a task runs: keep going, out of sight.
    func continueInBackground() {
        guard phase == .working else { return cancel() }
        inBackground = true
    }

    func transcribing() { phase = .transcribing }
    func needsModel() { phase = .needsModel }
    func fail(_ message: String) { phase = .failed(message) }

    /// Stops whatever it's doing (the notch closed, Esc).
    func cancel() {
        task?.cancel()
        task = nil
        proposal = nil
        inBackground = false
        unseenResult = false
        followUp = nil
        question = ""
        phase = .idle
    }

    /// What you said, transcribed: run it.
    func handle(_ text: String) {
        heard = text
        live = ""
        status = ""
        steps = []
        speaks = true
        streamed = ("", 0, 0)
        inBackground = false
        reply = ""
        resultSymbol = nil
        proposal = nil
        let pending = pending()
        switch VoiceRouting.route(text, pending: pending) {
        case .message(let message):
            badge("mic.slash", message, duration: 2.5)
        case .decide(let id, let answer):
            pending.first { $0.id == id }?.resolve(answer == .allow ? .allow : .deny)
            badge(answer == .allow ? "checkmark" : "xmark", answer == .allow ? "Allowed" : "Denied",
                  tint: answer == .allow ? .green : .orange)
        case .app(let name, let open, let full):
            if let app = findApp(name) {
                if open {
                    openApp(app)
                    badge("arrow.up.forward.app.fill", app.name)
                } else {
                    badge("xmark.app.fill", quitApp(app) ? "Quit \(app.name)" : "\(app.name) isn't open")
                }
            } else {
                runViaJevOrDoIt(full)
            }
        case .row(let id, let request):
            if id == VoiceRouting.doItRow { runViaJevOrDoIt(request) } else { run(rowID: id, request) }
        }
    }

    /// Jev first, if it's quick and sure; else Do it.
    private func runViaJevOrDoIt(_ text: String) {
        let actions = commands(text).actions
        guard JevSettings.isAvailable, !actions.isEmpty else { return run(rowID: VoiceRouting.doItRow, text) }
        phase = .working
        task = Task { [weak self] in
            guard let self else { return }
            let reading = await self.jev(text, actions)
            guard !Task.isCancelled else { return }
            guard let (interpretation, action) = reading else { return self.run(rowID: VoiceRouting.doItRow, text) }
            let summary = action.summary(interpretation.choices)
            self.log.notice("Jev read \(action.id, privacy: .public) (\(interpretation.confidence, privacy: .public))")
            if action.risk == .safe {
                action.perform(interpretation.choices)
                self.phase = .idle
                if let app = action.revealsApp { self.present(.reveal(app)) } else { self.badge(action.symbol, summary) }
            } else {
                // It changes something: show what it understood, and wait for you.
                self.proposal = (summary, { action.perform(interpretation.choices) })
                self.phase = .answered
                self.present(.panel)
            }
        }
    }

    // MARK: Follow-ups

    /// Where an answer to a question it asked goes: back to Do it (same conversation), or into the open chat.
    /// `doIt`: it asked you something, so what you say is the answer (straight back, "yes" included).
    /// `conversation`: it answered; anything you add is a new request that carries on the same conversation.
    enum FollowUp: Equatable { case doIt, conversation, chat(String) }

    private(set) var followUp: FollowUp?
    /// The question being answered, shown above the waveform while it listens.
    private(set) var question = ""
    /// A reply asked something: the engine listens once it's been said.
    @ObservationIgnored var onFollowUp: () -> Void = {}

    /// A reply that ends by asking you something.
    static func asks(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
    }

    /// A chat tab's reply asked something (`text` is what was read out).
    func chatAsked(service: String, _ text: String) {
        followUp = .chat(service)
        reply = text
    }

    /// Listening for the answer to `reply`.
    func listenForFollowUp() {
        question = reply
        live = ""
        phase = .listening
    }

    /// No answer came: back to showing the question.
    func stopWaitingForFollowUp() {
        followUp = nil
        guard phase == .listening else { return }
        reply = question
        phase = .answered
    }

    /// Your answer: straight to whoever asked (not through the rules; "yes" or "the first one" are answers here).
    func answerFollowUp(_ text: String) {
        let target = followUp
        followUp = nil
        question = ""
        switch target {
        case .chat(let service):
            heard = text
            reply = ""
            NotchSpeech.shared.speakNextChatReply = true
            AskAI.shared.send(text, service: service, submit: true, here: true)
            NotchSpeech.shared.speakNextChatReply = false
            phase = .idle
            present(.reveal("chat"))
        case .conversation:
            // Anything: the usual rules, and Do it picks up where it left off.
            handle(text)
        case .doIt, nil:
            heard = text
            live = ""
            reply = ""
            run(rowID: VoiceRouting.doItRow, text)
        }
    }

    /// A short result shown in the open panel (instead of a badge beside the closed notch).
    func show(result: String, symbol: String? = nil) {
        reply = result
        resultSymbol = symbol
        phase = .answered
    }

    func confirmProposal() {
        proposal?.run()
        let summary = proposal?.summary ?? ""
        proposal = nil
        reply = "Done: " + summary
    }

    /// A row the apps offer for `text` (Do it, Ask Claude, a ChatGPT chat, an agent).
    private func run(rowID: String, _ text: String) {
        let offered = commands(text)
        guard let item = (offered.fallbacks + offered.items).first(where: { $0.id == rowID }) else {
            return badge("questionmark", "Nothing can do that")
        }
        if let produce = item.answer {
            phase = .working
            status = rowID == VoiceRouting.doItRow ? "Thinking" : ""
            present(.panel)
            let showsStatus = rowID == VoiceRouting.doItRow
            NotchSpeech.shared.voiceTaskRunning = true
            task = Task { [weak self] in
                defer { NotchSpeech.shared.voiceTaskRunning = false }
                do {
                    let text = try await produce { partial in
                        guard let self else { return }
                        let step = ToolStep.decode(partial)
                        if !showsStatus || step.isReply {
                            // The reply as it's written: shown, and read out a sentence at a time.
                            self.reply = step.title
                            self.feedSpeech(step.title, final: false)
                        } else {
                            self.status = step.title
                            if step.index > 0, !self.steps.contains(where: { $0.index == step.index }) {
                                self.steps.append(step)
                            }
                        }
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.reply = text
                    self.phase = .answered
                    // It handed off to a chat tab (a ChatGPT conversation): that's on screen now.
                    if text.hasPrefix("Opened “") || text == "Asked ChatGPT." {
                        self.present(.reveal("chat"))
                        return
                    }
                    let wasHidden = self.inBackground
                    if self.inBackground {
                        // Out of sight: a short badge, and the reply read out; opening the notch shows it all.
                        self.inBackground = false
                        self.unseenResult = true
                        let short = SpokenText.summary(text, sentences: 1)
                        self.present(.badge(NotchTransient(id: "voice", systemImage: "checkmark.circle.fill",
                                                           text: short.count > 42 ? String(short.prefix(40)) + "…" : short,
                                                           tint: .green, duration: 4)))
                        self.phase = .answered
                    }
                    if self.speaks {
                        // Already reading it out as it came: just the rest. Else all of it now.
                        if self.streamed.total > 0, !wasHidden { self.feedSpeech(text, final: true) } else { self.speak(text) }
                    }
                    // Once it's said it, listen a moment for you to answer its question or carry on.
                    if !wasHidden {
                        self.followUp = rowID == VoiceRouting.doItRow && Self.asks(text) ? .doIt : .conversation
                        self.onFollowUp()
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.phase = .failed(error.localizedDescription)
                    if self?.inBackground == true {
                        self?.inBackground = false
                        self?.unseenResult = true
                        self?.present(.badge(NotchTransient(id: "voice", systemImage: "exclamationmark.triangle.fill",
                                                            text: "Couldn't do that", tint: .orange, duration: 3)))
                    }
                }
            }
            return
        }
        // Sent somewhere else (a ChatGPT chat, a new agent): its reply is read out there when it lands.
        NotchSpeech.shared.speakNextChatReply = true
        item.run()
        NotchSpeech.shared.speakNextChatReply = false
        phase = .idle
        if let app = item.revealsApp { present(.reveal(app)) } else { badge(item.symbol, item.title) }
    }

    private func badge(_ symbol: String, _ text: String, tint: Color = .white, duration: TimeInterval = 1.6) {
        phase = .idle
        present(.badge(NotchTransient(id: "voice", systemImage: symbol, text: text, tint: tint, duration: duration)))
    }

    /// Jev picks among the actions, within the budget; only a confident reading counts.
    static func askJev(_ text: String, _ actions: [CommandAction]) async -> (CommandInterpretation, CommandAction)? {
        let request = CommandRouting.request(query: text, actions: actions, context: .current(), redactor: Jev.redactor())
        guard let answers = try? await Jev.ask(state: request.state, questions: request.questions, timeout: jevBudget),
              let reading = CommandRouting.interpret(answers, actions: actions, options: request.options),
              reading.confidence >= 0.8,
              let action = actions.first(where: { $0.id == reading.actionID }) else { return nil }
        return (reading, action)
    }
}
