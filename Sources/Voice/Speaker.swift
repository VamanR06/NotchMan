import AVFoundation
import Foundation

/// Says replies out loud with the system's speech voices (the best installed one for your language, or the one
/// picked in Settings).
@MainActor
public final class Speaker: NSObject {
    public static let shared = Speaker()
    public static let voiceKey = "voice.speechVoice"
    public static let enabledKey = "voice.speakReplies"

    private let synthesizer = AVSpeechSynthesizer()

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    public func speak(_ text: String) {
        guard !text.isEmpty else { return }
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    public var isSpeaking: Bool { synthesizer.isSpeaking }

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
