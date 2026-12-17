import AppKit
import NotchKit
import SwiftUI
import Voice
import os

/// The command bar: type to find anything the apps offer, or say what you want done. Local matches show as you type;
/// a moment after you pause, Jev reads the request and offers the action it means at the top.
@MainActor @Observable
final class CommandBarModel {
    enum Row: Identifiable {
        case action(CommandInterpretation, CommandAction)
        case item(CommandItem)
        /// Opens a Claude chat with the text typed in, when no app offers its own fallbacks.
        case askClaude(String)

        var id: String {
            switch self {
            case .action(let interpretation, _): "action:" + interpretation.actionID
            case .item(let item): "item:" + item.id
            case .askClaude: "ask"
            }
        }
    }

    /// An item's answer, shown in place of the rows; `text` grows while it streams in.
    struct Answer {
        let title: String
        var text: String?
        var error: String?
        var isDone = false
        var isLoading: Bool { !isDone && error == nil }
    }

    /// Talking to the bar (hold ⌥Space).
    enum VoiceState: Equatable {
        case idle, listening, transcribing
        /// The voice model isn't on this Mac yet.
        case needsModel
        case failed(String)
    }

    var voice: VoiceState = .idle
    /// What you said didn't run anything ("Nothing is waiting for an answer"), or what a spoken yes/no did.
    private(set) var notice: String?
    /// The microphone, for the level meter.
    @ObservationIgnored var capture: VoiceCapture?
    /// Esc while listening or transcribing.
    @ObservationIgnored var onCancelVoice: () -> Void = {}
    /// The answer showing was asked for by voice, so it's said out loud when it's done.
    private(set) var speaksAnswer = false
    /// A spoken request is running or its result is showing: the notch stays open for it (see `NotchEngine.commandRan`).
    @ObservationIgnored private(set) var runningVoice = false

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            notice = nil
            confirming = nil
            if answer != nil { closeAnswer() }  // typing again goes back to the results
            update()
        }
    }
    private(set) var rows: [Row] = []
    var selection = 0
    /// Jev is reading the request.
    private(set) var isAsking = false
    /// A risky action waiting for a second Return.
    private(set) var confirming: String?
    /// An answer being shown (Esc goes back to the rows).
    private(set) var answer: Answer?
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    @ObservationIgnored private var fallbacks: [CommandItem] = []

    /// What the apps offer for a query.
    @ObservationIgnored var commands: (String) -> NotchCommands = { _ in .none }
    /// Something ran: show `app` (or close the notch when nil).
    @ObservationIgnored var onRun: (String?) -> Void = { _ in }
    /// Pause after typing before asking Jev.
    @ObservationIgnored var debounce: Duration = .milliseconds(250)
    @ObservationIgnored private var interpretation: (CommandInterpretation, CommandAction)?
    @ObservationIgnored private var jevTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "command-bar")

    func reset() {
        jevTask?.cancel()
        answerTask?.cancel()
        answer = nil
        speaksAnswer = false
        notice = nil
        if voice != .listening && voice != .transcribing { voice = .idle }
        query = ""
        interpretation = nil
        rows = []
        selection = 0
        confirming = nil
        isAsking = false
    }

    /// Local results at once; Jev after a pause, for requests of two or more words.
    func update() {
        jevTask?.cancel()
        isAsking = false
        interpretation = nil
        let text = query.trimmingCharacters(in: .whitespaces)
        let offered = commands(text)
        fallbacks = text.isEmpty ? [] : offered.fallbacks
        rebuild(items: text.isEmpty ? [] : CommandRouting.search(text, in: offered.items))
        guard Self.shouldAskJev(text), !offered.actions.isEmpty, JevSettings.isAvailable else { return }
        isAsking = true
        jevTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            // Built after the pause (redacting every choice takes a moment), not on every keystroke.
            let request = CommandRouting.request(query: text, actions: offered.actions, context: .current(),
                                                 redactor: Jev.redactor())
            do {
                let answers = try await Jev.ask(state: request.state, questions: request.questions, timeout: 2)
                guard let self, !Task.isCancelled, self.query.trimmingCharacters(in: .whitespaces) == text else { return }
                self.isAsking = false
                if let reading = CommandRouting.interpret(answers, actions: offered.actions, options: request.options),
                   let action = offered.actions.first(where: { $0.id == reading.actionID }) {
                    self.interpretation = (reading, action)
                    self.rebuild(items: CommandRouting.search(text, in: offered.items))
                }
            } catch {
                self?.isAsking = false
                self?.log.notice("Jev couldn't read the request: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func show(_ produce: @escaping @MainActor (@escaping @MainActor (String) -> Void) async throws -> String,
                      title: String) {
        answerTask?.cancel()
        answer = Answer(title: title)
        answerTask = Task { [weak self] in
            do {
                let text = try await produce { partial in
                    guard !Task.isCancelled, self?.answer?.isDone == false else { return }
                    self?.answer?.text = partial
                }
                guard !Task.isCancelled else { return }
                self?.answer?.text = text
                self?.answer?.isDone = true
                if self?.speaksAnswer == true { NotchSpeech.shared.say(reply: text) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.answer?.error = error.localizedDescription
            }
        }
    }

    /// Back from an answer to the rows (Esc); stops it if it's still coming.
    func closeAnswer() {
        answerTask?.cancel()
        answer = nil
        speaksAnswer = false
    }

    // MARK: Voice

    static func title(of row: Row) -> String {
        switch row {
        case .action(let reading, let action): action.summary(reading.choices)
        case .item(let item): item.title
        case .askClaude(let text): "Ask Claude: “\(text)”"
        }
    }

    func startVoice() {
        notice = nil
        voice = .listening
    }

    /// What you said, transcribed: answer what's waiting, or run the row its rules pick (see `VoiceRouting`).
    func submitVoice(_ text: String, pending: [PendingDecision]) {
        voice = .idle
        switch VoiceRouting.route(text, pending: pending) {
        case .message(let message):
            if answer == nil { query = text }
            notice = message
        case .decide(let id, let spoken):
            guard let decision = pending.first(where: { $0.id == id }) else { return }
            decision.resolve(spoken == .allow ? .allow : .deny)
            notice = (spoken == .allow ? "Allowed: " : "Denied: ") + decision.summary
        case .row(let id, let request):
            closeAnswer()
            query = request
            let row = rows.first { if case .item(let item) = $0 { item.id == id } else { false } } ?? rows.first
            guard let row else { return }
            selection = rows.firstIndex { $0.id == row.id } ?? 0
            speaksAnswer = true
            NotchSpeech.shared.speakNextChatReply = true
            runningVoice = true
            let title = Self.title(of: row)
            run(row)
            runningVoice = false
            NotchSpeech.shared.speakNextChatReply = false
            // A row that needs a second Return waits for it; one that answers in the bar shows it. Anything else ran
            // somewhere else: say so here, and leave the notch open until you close it.
            if confirming == nil, answer == nil {
                speaksAnswer = false
                notice = "Done: " + title
            }
        }
    }

    /// One word is a search; two or more might be a request.
    static func shouldAskJev(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count >= 2
    }

    private func rebuild(items: [CommandItem]) {
        let selectedID = rows.indices.contains(selection) ? rows[selection].id : nil
        var rows: [Row] = []
        if let (reading, action) = interpretation { rows.append(.action(reading, action)) }
        rows += items.map(Row.item)
        let text = query.trimmingCharacters(in: .whitespaces)
        rows += fallbacks.map(Row.item)
        if !text.isEmpty && fallbacks.isEmpty { rows.append(.askClaude(text)) }
        self.rows = rows
        // Jev's reading arriving moves the selection to it only if you hadn't moved off the first row.
        selection = interpretation != nil && (selection == 0 || selectedID == nil) ? 0
            : min(rows.firstIndex { $0.id == selectedID } ?? 0, max(rows.count - 1, 0))
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(selection + step, 0), rows.count - 1)
        confirming = nil
    }

    func runSelected() {
        guard answer == nil, rows.indices.contains(selection) else { return }
        run(rows[selection])
    }

    func run(_ row: Row) {
        switch row {
        case .action(let reading, let action):
            if action.risk == .confirm && confirming != row.id {
                confirming = row.id
                return
            }
            action.perform(reading.choices)
            onRun(action.revealsApp)
        case .item(let item):
            if item.needsConfirm && confirming != row.id {
                confirming = row.id
                return
            }
            if let produce = item.answer {
                show(produce, title: item.title)
                return
            }
            item.run()
            onRun(item.revealsApp)
        case .askClaude(let text):
            AskAI.shared.send(text, service: "claude")
            onRun("chat")
        }
        reset()
    }
}

/// The bar's view: a field, then the rows. Over the selected app's content while it's open.
struct CommandBarView: View {
    @Bindable var bar: CommandBarModel
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.5))
                TextField("Find anything, or say what to do — “move the pdf I downloaded to Resumes”", text: $bar.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($focused)
                    .onSubmit(bar.runSelected)
                    .onKeyPress(.downArrow) { bar.move(1); return .handled }
                    .onKeyPress(.upArrow) { bar.move(-1); return .handled }
                    .onKeyPress(.escape) {
                        Speaker.shared.stop()
                        if bar.voice == .listening || bar.voice == .transcribing { bar.onCancelVoice() }
                        else if bar.answer != nil { bar.closeAnswer() } else if bar.query.isEmpty { close() } else { bar.query = "" }
                        return .handled
                    }
                if bar.isAsking { NotchSpinner(size: 11, lineWidth: 1.6) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.1)))

            if bar.voice != .idle {
                VoiceStrip(state: bar.voice, capture: bar.capture)
            } else if let notice = bar.notice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                    .padding(.horizontal, 12)
            }

            if let answer = bar.answer {
                AnswerView(answer: answer, spoken: bar.speaksAnswer, back: bar.closeAnswer)
            } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(bar.rows.enumerated()), id: \.element.id) { index, row in
                            CommandRowView(row: row, selected: index == bar.selection,
                                           confirming: bar.confirming == row.id)
                                .id(row.id)
                                .onTapGesture {
                                    bar.selection = index
                                    bar.run(row)
                                }
                        }
                        if bar.rows.isEmpty && bar.voice == .idle { hints }
                    }
                }
                .onChange(of: bar.selection) { _, index in
                    if bar.rows.indices.contains(index) { proxy.scrollTo(bar.rows[index].id) }
                }
            }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black)
        .onAppear { focused = true }
        // Closing the bar (or the notch) stops whatever it was doing, such as Claude answering.
        .onDisappear { bar.reset() }
    }

    private var hints: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Find shelved files, downloads, folders, agents and tasks by name.")
            Text(JevSettings.isAvailable
                 ? "Or describe what you want: “approve the agent in NotchMan”, “check off call recruiter”."
                 : "Connect Jev in Settings → Intelligence to describe what you want in your own words.")
            Text(VoiceSettings.isEnabled ? "Hold \(HotKey.preset.title) to talk instead: “turn on dark mode”, “hey chat, …”."
                                          : "↑↓ to choose · Return to run · Esc to close")
            if VoiceSettings.isEnabled { Text("↑↓ to choose · Return to run · Esc to close") }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.45))
        .padding(.horizontal, 12).padding(.top, 4)
    }
}

/// Claude's answer (or the error), with the question above it.
private struct AnswerView: View {
    let answer: CommandBarModel.Answer
    /// Asked by voice: the reply shows as it's spoken.
    let spoken: Bool
    let back: () -> Void
    private var speaker: Speaker { Speaker.shared }

    /// The words being said, lit up as they're spoken (the rest dim), while the reply is read out.
    private var showsSpokenWords: Bool {
        spoken && answer.isDone && speaker.isSpeaking && !speaker.transcript.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle").foregroundStyle(.orange)
                Text(answer.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Spacer()
                if spoken && speaker.isSpeaking {
                    Button { speaker.stop() } label: {
                        Label("Stop", systemImage: "speaker.slash.fill").font(.system(size: 10))
                    }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                }
                Button("Back (Esc)", action: back).buttonStyle(.plain).font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    if showsSpokenWords {
                        SpokenWords(text: speaker.transcript, spoken: speaker.spokenCount)
                    } else if let text = answer.text, !text.isEmpty, !(spoken && answer.isLoading) {
                        Text(text).textSelection(.enabled)
                    }
                    ForEach(PendingDecisions.shared.forCommandBar) { decision in
                        DecisionChip(decision: decision)
                    }
                    if let error = answer.error {
                        Text(error).foregroundStyle(.orange)
                    } else if answer.isLoading {
                        HStack(spacing: 6) {
                            NotchSpinner(size: 11, lineWidth: 1.6)
                            Text(!PendingDecisions.shared.forCommandBar.isEmpty ? "Waiting for you · or hold the shortcut and say “yes” or “no”"
                                 : answer.text?.isEmpty == false ? "Still going… (Esc stops)" : "Thinking… (Esc stops)")
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct CommandRowView: View {
    let row: CommandBarModel.Row
    let selected: Bool
    let confirming: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .frame(width: 18)
                .foregroundStyle(isAction ? Color.accentColor : .white.opacity(0.7))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: isAction ? .semibold : .regular)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            Text(trailing)
                .font(.system(size: 10, weight: confirming ? .semibold : .regular))
                .foregroundStyle(confirming ? .orange : .white.opacity(selected ? 0.6 : 0.35))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(selected ? 0.14 : 0)))
        .contentShape(Rectangle())
    }

    private var isAction: Bool { if case .action = row { true } else { false } }

    private var symbol: String {
        switch row {
        case .action(_, let action): action.symbol
        case .item(let item): item.symbol
        case .askClaude: "sparkle"
        }
    }

    private var title: String {
        switch row {
        case .action(let reading, let action): action.summary(reading.choices)
        case .item(let item): item.title
        case .askClaude(let text): "Ask Claude: “\(text)”"
        }
    }

    private var subtitle: String? {
        switch row {
        case .action(let reading, _): "Jev · \(Int((reading.confidence * 100).rounded()))% sure"
        case .item(let item): [item.kind, item.subtitle].compactMap { $0 }.joined(separator: " · ")
        case .askClaude: "Opens a new Claude chat with this typed in"
        }
    }

    private var trailing: String {
        if confirming { return "Return again to confirm" }
        if case .item(let item) = row, item.needsConfirm, selected { return "↩ (asks first)" }
        if case .action(_, let action) = row, action.risk == .confirm, selected { return "↩ (asks first)" }
        return selected ? "↩" : ""
    }
}

/// Listening (with the microphone's level), working out what you said, or why it can't listen.
private struct VoiceStrip: View {
    let state: CommandBarModel.VoiceState
    let capture: VoiceCapture?
    private var transcriber: Transcriber { Transcriber.shared }

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .listening:
                Image(systemName: "mic.fill").foregroundStyle(.red)
                LevelBars(level: capture?.level ?? 0)
                Text("Listening… release to send").foregroundStyle(.white.opacity(0.7))
            case .transcribing:
                NotchSpinner(size: 11, lineWidth: 1.6)
                Text(transcriber.phase == .loading ? "Loading the voice model…" : "Working out what you said…")
                    .foregroundStyle(.white.opacity(0.7))
            case .needsModel:
                Image(systemName: "arrow.down.circle").foregroundStyle(.white.opacity(0.7))
                modelText
                Spacer(minLength: 6)
                if case .downloading = transcriber.phase {} else if transcriber.phase != .loading {
                    Button("Download") { Task { try? await transcriber.prepare() } }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                }
            case .failed(let message):
                Image(systemName: "mic.slash").foregroundStyle(.orange)
                Text(message).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
            case .idle:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var modelText: some View {
        switch transcriber.phase {
        case .downloading(let fraction):
            Text("Downloading the voice model… \(Int(fraction * 100))%").foregroundStyle(.white.opacity(0.7))
        case .loading:
            Text("Getting the voice model ready…").foregroundStyle(.white.opacity(0.7))
        case .ready:
            Text("Ready. Hold the shortcut again to talk.").foregroundStyle(.white.opacity(0.7))
        case .failed(let error):
            Text("Couldn't get the voice model: \(error)").foregroundStyle(.orange).lineLimit(2)
        case .notDownloaded:
            Text("Talking needs a one-time download (about 500 MB, stays on this Mac).").foregroundStyle(.white.opacity(0.7))
        }
    }
}

private struct LevelBars: View {
    let level: Double
    private let weights: [Double] = [0.55, 0.85, 1, 0.75, 0.5]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(weights.indices, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(0.8))
                    .frame(width: 2.5, height: 3 + 11 * min(1, level * weights[index]))
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

/// "Do it" waiting on you: what it wants to run, with Allow / Always / Deny (or say “yes” / “no”).
private struct DecisionChip: View {
    let decision: PendingDecision

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(decision.risk == nil ? .orange : .red)
                Text(decision.action).font(.system(size: 11, weight: .semibold))
                if let risk = decision.risk {
                    Text(risk).font(.system(size: 10)).foregroundStyle(.red.opacity(0.9))
                }
            }
            Text(decision.summary)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(3)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                chipButton("Allow", prominent: true) { decision.resolve(.allow) }
                if decision.alwaysLabel != nil { chipButton("Always") { decision.resolve(.always) } }
                chipButton("Deny") { decision.resolve(.deny) }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
    }

    private func chipButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: prominent ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Capsule().fill(prominent ? Color.accentColor : .white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}

/// A reply being read out: the part already said is bright, the rest dim, so the words appear as they're spoken.
private struct SpokenWords: View {
    let text: String
    let spoken: Int

    var body: some View {
        let cut = text.index(text.startIndex, offsetBy: min(max(spoken, 0), text.count))
        var said = AttributedString(String(text[..<cut]))
        said.foregroundColor = .white
        var rest = AttributedString(String(text[cut...]))
        rest.foregroundColor = .white.opacity(0.28)
        return Text(said + rest)
            .font(.system(size: 14, weight: .medium))
            .animation(.easeOut(duration: 0.12), value: spoken)
    }
}
