import NotchKit
import SwiftUI
import Voice

/// The open notch while you talk to it. Listening: a waveform, and your words as they're transcribed. Then one line
/// at a time: what it's doing ("Opening trello.com"), and the reply, lighting up as it's spoken.
struct VoicePanel: View {
    let session: VoiceSession
    let capture: VoiceCapture
    var close: () -> Void = {}
    private var speaker: Speaker { Speaker.shared }
    private var transcriber: Transcriber { Transcriber.shared }
    private var decisions: [PendingDecision] { PendingDecisions.shared.forCommandBar }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch session.phase {
            case .listening, .transcribing:
                listening
            case .needsModel:
                Label(modelText, systemImage: "arrow.down.circle").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
            default:
                said
                if !session.steps.isEmpty {
                    VoiceSteps(steps: session.steps, working: session.phase == .working)
                }
                result
            }
            ForEach(decisions) { decision in DecisionChip(decision: decision) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if session.phase != .listening || !session.question.isEmpty {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(NotchIconButtonStyle(size: 22))
                    .help("Close (Esc)")
            }
        }
        .animation(.easeOut(duration: 0.2), value: session.phase)
        .animation(.easeOut(duration: 0.12), value: session.live)
    }

    /// The waveform, and what you've said so far.
    private var listening: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.question.isEmpty {
                // Answering its question: the question stays in view.
                Text(SpokenText.ending(session.question, sentences: 2))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
            HStack(spacing: 10) {
                Waveform(level: session.phase == .listening ? session.level() : 0.06,
                         tint: session.phase == .listening ? .accentColor : .white.opacity(0.5))
                Text(session.phase == .listening ? session.focused.map { "To \($0.spoken)" } ?? "Listening" : "Got it")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(session.phase == .listening ? NotchStyle.accent(for: "voice") : .white.opacity(0.5))
                    .textCase(.uppercase)
                    .tracking(0.8)
            }
            Text(session.live.isEmpty ? placeholder : session.live)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(session.live.isEmpty ? .white.opacity(0.3) : .white)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.interpolate)
        }
    }

    private var placeholder: String {
        switch session.followUp {
        case .doIt, .chat: "Your answer…"
        case .conversation: "Anything else?"
        case nil: session.focused == nil ? "Go ahead…" : "Go ahead, or “go back”…"
        }
    }

    /// What you said, all of it, small, above the result.
    private var said: some View {
        Text(session.heard)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NotchStyle.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.trailing, 28)
    }

    @ViewBuilder private var result: some View {
        switch session.phase {
        case .working:
            if !session.reply.isEmpty {
                // Answering: the reply as it's written (and read out).
                reply
            } else if decisions.isEmpty, session.steps.isEmpty {
                // Once it's calling tools, the step list says what it's doing; this line is for before that.
                HStack(spacing: 10) {
                    NotchSpinner(size: 14, lineWidth: 1.8)
                    Text(session.status.isEmpty ? "Working" : session.status)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .contentTransition(.opacity)
                }
            }
        case .answered:
            if let proposal = session.proposal {
                VStack(alignment: .leading, spacing: 10) {
                    Text(proposal.summary).font(.system(size: 18, weight: .semibold))
                    HStack(spacing: 8) {
                        PillButton("Do it", prominent: true, action: session.confirmProposal)
                        PillButton("Cancel", action: session.cancel)
                    }
                }
            } else if let symbol = session.resultSymbol {
                Label(session.reply, systemImage: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                reply
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 14)).foregroundStyle(.orange).lineLimit(3)
        default:
            EmptyView()
        }
    }

    /// The reply: while it's read out, the words light up as they're said; else the text, selectable.
    @ViewBuilder private var reply: some View {
        if speaker.isSpeaking, !speaker.transcript.isEmpty {
            ScrollView(.vertical, showsIndicators: false) {
                SpokenWords(text: speaker.transcript, spoken: speaker.spokenCount)
            }
            .defaultScrollAnchor(.bottom)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                Text(session.reply)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var modelText: String {
        switch transcriber.phase {
        case .downloading(let fraction): "Getting the voice model ready… \(Int(fraction * 100))%"
        case .loading: "Getting the voice model ready…"
        case .failed(let error): "Couldn't get the voice model: \(error)"
        default: "Talking needs a one-time download (about 500 MB). Settings → General → Voice."
        }
    }
}

/// What a task did: each tool call, with the call itself (the command, the page, the connector call) underneath.
/// While it works the latest few show, the newest with a spinner; once it's answered they fold into one line you
/// can open.
struct VoiceSteps: View {
    let steps: [ToolStep]
    let working: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if working || expanded {
                if !working {
                    toggle
                }
                let shown = working ? Array(steps.suffix(5)) : steps
                if working, steps.count > shown.count {
                    Text("\(steps.count - shown.count) earlier")
                        .font(.system(size: 10.5)).foregroundStyle(NotchStyle.tertiary)
                }
                ForEach(shown, id: \.index) { step in
                    row(step, current: working && step.index == steps.last?.index)
                }
            } else {
                toggle
            }
        }
        .animation(NotchStyle.snappy, value: steps.count)
        .animation(NotchStyle.snappy, value: expanded)
    }

    private var toggle: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                Text(steps.map(\.title).uniqued().prefix(3).joined(separator: " · "))
                    .foregroundStyle(NotchStyle.quaternary)
                    .lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(NotchStyle.tertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ step: ToolStep, current: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                if current {
                    NotchSpinner(size: 9, lineWidth: 1.4)
                } else {
                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(NotchStyle.accent(for: "voice").opacity(0.8))
                }
            }
            .frame(width: 11)
            Text(step.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(current ? NotchStyle.primary : NotchStyle.secondary)
                .fixedSize()
            if let detail = step.detail {
                Text(detail)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(NotchStyle.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(detail)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}

/// A clear "it's listening" mark: bars that follow your voice, with a gentle idle sway so it never looks frozen.
struct Waveform: View {
    let level: Double
    var tint: Color = .accentColor
    private let weights: [Double] = [0.35, 0.6, 0.85, 1, 0.8, 0.55, 0.3]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(weights.indices, id: \.self) { index in
                    let sway = (sin(time * 5 + Double(index) * 0.9) + 1) / 2 * 0.18
                    Capsule()
                        .fill(tint)
                        .frame(width: 3.5, height: 5 + 19 * min(1, max(sway, level * weights[index] * 1.4)))
                }
            }
            .frame(height: 24)
        }
    }
}

struct LevelBars: View {
    let level: Double
    private let weights: [Double] = [0.55, 0.85, 1, 0.75, 0.5]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(weights.indices, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(0.85))
                    .frame(width: 3, height: 4 + 12 * min(1, level * weights[index]))
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

/// A reply being read out: the part already said is bright, the rest dim, so the words appear as they're spoken.
struct SpokenWords: View {
    let text: String
    let spoken: Int

    var body: some View {
        let cut = text.index(text.startIndex, offsetBy: min(max(spoken, 0), text.count))
        var said = AttributedString(String(text[..<cut]))
        said.foregroundColor = .white
        var rest = AttributedString(String(text[cut...]))
        rest.foregroundColor = .white.opacity(0.22)
        return Text(said + rest)
            .font(.system(size: 17, weight: .medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.12), value: spoken)
    }
}

/// Do it waiting on you: what it wants to run, with Allow / Always / Deny (or say “yes” / “no”).
struct DecisionChip: View {
    let decision: PendingDecision

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                PillButton("Allow", prominent: true) { decision.resolve(.allow) }
                if decision.alwaysLabel != nil { PillButton("Always") { decision.resolve(.always) } }
                PillButton("Deny") { decision.resolve(.deny) }
            }
        }
        .padding(10)
        .notchCard(radius: 12)
    }
}

struct PillButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    init(_ title: String, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: prominent ? .semibold : .regular))
                .padding(.horizontal, 11).padding(.vertical, 4)
                .background(Capsule().fill(prominent ? NotchStyle.accent(for: "voice") : .white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
