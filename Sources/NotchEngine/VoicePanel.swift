import NotchKit
import SwiftUI
import Voice

/// The open notch while you talk to it. Listening: a waveform, and your words as they're transcribed. Then one line
/// at a time: what it's doing ("Opening trello.com"), and the reply, lighting up as it's spoken.
struct VoicePanel: View {
    let session: VoiceSession
    let capture: VoiceCapture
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
                result
            }
            ForEach(decisions) { decision in DecisionChip(decision: decision) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black)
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
                Text(session.phase == .listening ? "Listening" : "Got it")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(session.phase == .listening ? Color.accentColor : .white.opacity(0.5))
                    .textCase(.uppercase)
                    .tracking(0.8)
            }
            Text(session.live.isEmpty ? placeholder : session.live)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(session.live.isEmpty ? .white.opacity(0.3) : .white)
                .lineLimit(3)
                .contentTransition(.interpolate)
        }
    }

    private var placeholder: String {
        switch session.followUp {
        case .doIt, .chat: "Your answer…"
        case .conversation: "Anything else?"
        case nil: "Go ahead…"
        }
    }

    /// What you said, small, above the result.
    private var said: some View {
        Text(session.heard)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.45))
            .lineLimit(1)
    }

    @ViewBuilder private var result: some View {
        switch session.phase {
        case .working:
            if decisions.isEmpty {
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
            } else if speaker.isSpeaking, !speaker.transcript.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    SpokenWords(text: speaker.transcript, spoken: speaker.spokenCount)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(session.reply)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 14)).foregroundStyle(.orange).lineLimit(3)
        default:
            EmptyView()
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
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.08)))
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
                .background(Capsule().fill(prominent ? Color.accentColor : .white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
