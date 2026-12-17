import AVFoundation
import Foundation

/// Says replies out loud: with Kokoro-82M once it's on this Mac (see `KokoroVoice`), else the system's speech voices
/// (the best installed one for your language, or the one picked in Settings).
@MainActor
public final class Speaker: NSObject {
    public static let shared = Speaker()
    public static let voiceKey = "voice.speechVoice"
    public static let enabledKey = "voice.speakReplies"
    /// "kokoro" (default) or "system".
    public static let engineKey = "voice.speechEngine"

    private let synthesizer = AVSpeechSynthesizer()

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    public static var usesKokoro: Bool {
        KokoroVoice.isSupported && (UserDefaults.standard.string(forKey: engineKey) ?? "kokoro") == "kokoro"
    }

    public func speak(_ text: String) {
        guard !text.isEmpty else { return }
        stop()
        if Self.usesKokoro {
            if KokoroVoice.shared.speak(text) { return }
            // Not ready yet: the system voice this time, and get Kokoro ready for the next reply.
            Task { try? await KokoroVoice.shared.prepare() }
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        KokoroVoice.shared.stop()
    }

    public var isSpeaking: Bool { synthesizer.isSpeaking || KokoroVoice.shared.isSpeaking }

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

/// Settings → General → Voice.
public enum VoiceSettings {
    /// Hold the command bar shortcut to talk.
    public static let enabledKey = "voice.holdToTalk"

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}
