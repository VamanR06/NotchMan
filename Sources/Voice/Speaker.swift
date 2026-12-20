import AVFoundation
import Foundation

/// Says replies out loud: with Kokoro-82M once it's on this Mac (see `KokoroVoice`), else the system's speech voices
/// (the best installed one for your language, or the one picked in Settings). It publishes what it's saying and how
/// far it has got, so the notch can show the words as they're spoken.
@MainActor @Observable
public final class Speaker: NSObject {
    public static let shared = Speaker()
    public static let voiceKey = "voice.speechVoice"
    public static let enabledKey = "voice.speakReplies"
    /// "kokoro" (default) or "system".
    public static let engineKey = "voice.speechEngine"

    /// What's being said (or was, last); empty once cleared.
    public private(set) var transcript = ""
    /// How many characters of `transcript` have been spoken.
    public private(set) var spokenCount = 0
    public private(set) var isSpeaking = false

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    /// Bumped by every new reply and stop, so late callbacks from an older one are ignored.
    @ObservationIgnored private var generation = 0
    /// Sentences queued and not yet played.
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var reveals: [Task<Void, Never>] = []
    /// When the sentences already scheduled (Kokoro) finish playing.
    @ObservationIgnored private var revealCursor = Date.distantPast
    /// Where each queued system-voice sentence starts in `transcript`.
    @ObservationIgnored private var utteranceStarts: [ObjectIdentifier: (start: Int, turn: Int)] = [:]

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    public static var usesKokoro: Bool {
        KokoroVoice.isSupported && (UserDefaults.standard.string(forKey: engineKey) ?? "kokoro") == "kokoro"
    }

    /// Says `text`, a sentence at a time: the first sentence starts as soon as it's made, and the rest are made
    /// while it plays.
    public func speak(_ text: String) {
        begin()
        for sentence in Self.sentences(text) { enqueue(sentence) }
    }

    /// Starts a new reply to be read out as it arrives (`enqueue` each sentence).
    public func begin() {
        stop()
        transcript = ""
        spokenCount = 0
    }

    /// Adds a sentence to what's being said: it plays after the ones before it.
    public func enqueue(_ sentence: String) {
        let sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }
        let start = transcript.isEmpty ? 0 : transcript.count + 1
        transcript += (transcript.isEmpty ? "" : " ") + sentence
        let end = transcript.count
        isSpeaking = true
        pending += 1
        let turn = generation
        if Self.usesKokoro, KokoroVoice.shared.isReady {
            // Kokoro says how long each sentence is once it's made; its words light up evenly while it plays.
            KokoroVoice.shared.enqueue(sentence) { [weak self] duration in
                self?.reveal(from: start, to: end, over: duration, turn: turn)
            } finished: { [weak self] in
                self?.sentenceDone(turn)
            }
            return
        }
        // Not ready yet: the system voice this time, and get Kokoro ready for the next reply.
        if Self.usesKokoro { Task { try? await KokoroVoice.shared.prepare() } }
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.voice = Self.voice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        utteranceStarts[ObjectIdentifier(utterance)] = (start, turn)
        synthesizer.speak(utterance)
    }

    /// Stops speaking. The words said so far stay (the rest is shown too) until `clear`.
    public func stop() {
        generation += 1
        pending = 0
        reveals.forEach { $0.cancel() }
        reveals = []
        revealCursor = .distantPast
        utteranceStarts = [:]
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        KokoroVoice.shared.stop()
        if isSpeaking {
            isSpeaking = false
            spokenCount = transcript.count
        }
    }

    /// Stops and forgets what was said (the notch closed).
    public func clear() {
        stop()
        transcript = ""
        spokenCount = 0
    }

    /// Sentences, trimmed, in order.
    public static func sentences(_ text: String) -> [String] {
        var found: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                found.append(sentence)
            }
        }
        return found
    }

    /// Lights up `start..<end` of the transcript evenly over `duration`, once the sentences queued before it have
    /// played.
    private func reveal(from start: Int, to end: Int, over duration: Double, turn: Int) {
        guard turn == generation else { return }
        let begins = max(Date(), revealCursor)
        revealCursor = begins.addingTimeInterval(duration)
        reveals.append(Task { [weak self] in
            let wait = begins.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            while !Task.isCancelled {
                guard let self, turn == self.generation else { return }
                let fraction = min(1, Date().timeIntervalSince(begins) / max(duration, 0.1))
                self.spokenCount = max(self.spokenCount, start + Int(Double(end - start) * fraction))
                if fraction >= 1 { return }
                try? await Task.sleep(for: .milliseconds(40))
            }
        })
    }

    /// A sentence finished playing: when it was the last one queued, it's done talking.
    private func sentenceDone(_ turn: Int) {
        guard turn == generation else { return }
        pending = max(0, pending - 1)
        guard pending == 0 else { return }
        reveals.forEach { $0.cancel() }
        reveals = []
        spokenCount = transcript.count
        isSpeaking = false
    }

    /// Voices for your language, best first: (identifier, "Ava (Premium)").
    public static func voices() -> [(id: String, name: String)] {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
            .map { voice in
                let quality = switch voice.quality {
                case .premium: " (Premium)"
                case .enhanced: " (Enhanced)"
                default: ""
                }
                return (voice.identifier, voice.name + quality)
            }
    }

    static func voice() -> AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: voiceKey), let picked = AVSpeechSynthesisVoice(identifier: id) {
            return picked
        }
        return voices().first.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
            ?? AVSpeechSynthesisVoice(language: Locale.current.identifier)
    }
}

/// The system voice reports each word as it starts it.
extension Speaker: AVSpeechSynthesizerDelegate {
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                              utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let said = (utterance.speechString as NSString).substring(to: min(range.location + range.length,
                                                                           (utterance.speechString as NSString).length)).count
        Task { @MainActor in
            guard let (start, turn) = self.utteranceStarts[id], turn == self.generation else { return }
            self.spokenCount = max(self.spokenCount, start + said)
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let (_, turn) = self.utteranceStarts.removeValue(forKey: id) else { return }
            self.sentenceDone(turn)
        }
    }
}

/// Settings → General → Voice.
public enum VoiceSettings {
    /// Hold the command bar shortcut to talk.
    public static let enabledKey = "voice.holdToTalk"

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}
