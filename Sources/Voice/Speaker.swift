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
    @ObservationIgnored private var reveal: Task<Void, Never>?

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

    public func speak(_ text: String) {
        guard !text.isEmpty else { return }
        stop()
        transcript = text
        spokenCount = 0
        isSpeaking = true
        if Self.usesKokoro {
            // Kokoro says how long the audio is once it's made; the words light up evenly over that time.
            let started = KokoroVoice.shared.speak(text) { [weak self] duration in
                self?.revealEvenly(over: duration, text: text)
            } finished: { [weak self] in
                self?.finish(text)
            }
            if started { return }
            // Not ready yet: the system voice this time, and get Kokoro ready for the next reply.
            Task { try? await KokoroVoice.shared.prepare() }
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }

    /// Stops speaking. The words said so far stay (the rest is shown too) until `clear`.
    public func stop() {
        reveal?.cancel()
        reveal = nil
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

    private func revealEvenly(over duration: Double, text: String) {
        reveal?.cancel()
        let start = Date()
        reveal = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.transcript == text else { return }
                let fraction = min(1, Date().timeIntervalSince(start) / max(duration, 0.1))
                self.spokenCount = Int(Double(text.count) * fraction)
                if fraction >= 1 { return }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func finish(_ text: String) {
        guard transcript == text else { return }
        reveal?.cancel()
        reveal = nil
        spokenCount = text.count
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
        let text = utterance.speechString
        let end = range.location + range.length
        Task { @MainActor in
            guard self.transcript == text else { return }
            self.spokenCount = (text as NSString).substring(to: min(end, (text as NSString).length)).count
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        Task { @MainActor in self.finish(text) }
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
