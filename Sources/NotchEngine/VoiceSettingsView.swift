import AppKit
import NotchKit
import SwiftUI
import Voice

/// Settings → General → Voice: hold to talk, the speech model, spoken replies, and the model "Do it" uses.
struct VoiceSettingsSection: View {
    @AppStorage(VoiceSettings.enabledKey) private var holdToTalk = true
    @AppStorage(Speaker.enabledKey) private var speakReplies = true
    @AppStorage(Speaker.voiceKey) private var speechVoice = ""
    @AppStorage(Speaker.engineKey) private var speechEngine = "kokoro"
    @AppStorage(SpokenSessions.updatesKey) private var saysUpdates = true
    @AppStorage(KokoroVoice.voiceKey) private var kokoroVoice = "af_heart"
    private let kokoro = KokoroVoice.shared
    /// `MacAssistant.modelKey` in the Agents app.
    @AppStorage("assistant.model") private var doItModel = "sonnet"
    /// `MacAssistant.autoApproveKey` in the Agents app.
    @AppStorage("assistant.autoApprove") private var doItAuto = false
    @AppStorage(WakeWord.enabledKey) private var wakeWord = false
    @AppStorage(WakeWord.nameKey) private var wakeName = ""
    @AppStorage(VoiceRouting.chatGPTTopicsKey) private var chatGPTTopics = VoiceRouting.defaultChatGPTTopics.joined(separator: ", ")
    @AppStorage(HotKey.defaultsKey) private var hotKey = HotKey.Preset.optionSpace.rawValue
    @State private var error: String?
    private let transcriber = Transcriber.shared
    private let voices = Speaker.voices()

    private var shortcut: String { HotKey.Preset(rawValue: hotKey)?.title ?? "the shortcut" }

    var body: some View {
        Section {
            Toggle(isOn: $holdToTalk) {
                Text("Hold \(shortcut) to talk")
                Text("Tap it for the command bar as usual; hold it, speak, and let go. “Turn on dark mode”, “hey chat, add a card to Trello”, “start an agent to fix the tests”, “yes”.")
            }
            Toggle(isOn: $wakeWord) {
                Text("Listen for “\(wakeName.isEmpty ? WakeWord.defaultName : wakeName)”")
                Text("Say “\(wakeName.isEmpty ? WakeWord.defaultName : wakeName), open Spotify”, or the name alone and then what you want. The microphone stays on while this is on (macOS shows its dot); what it hears is transcribed on this Mac and ignored unless it starts with the name.")
            }
            if wakeWord {
                TextField("Wake word", text: $wakeName, prompt: Text(WakeWord.defaultName))
            }
            TextField(text: $chatGPTTopics, prompt: Text("None")) {
                Text("Send to ChatGPT when I mention")
                Text("Services only your ChatGPT is connected to, separated by commas. Saying one sends the request to the ChatGPT tab, as “hey chat” does. Connectors you add on claude.ai (Trello, Notion) are used by Do it directly.")
            }
            LabeledContent {
                model
            } label: {
                Text("Speech model")
                Text("Parakeet, on this Mac. Nothing you say leaves it.")
            }
            Toggle(isOn: $speakReplies) {
                Text("Speak replies")
                Text("Says the first sentence or two of the answer to something you said.")
            }
            if speakReplies {
                Toggle(isOn: $saysUpdates) {
                    Text("Say when a session needs you")
                    Text("“bus-tracker wants to push to git.” Also when a Claude Code session finishes a longer turn or looks stuck. Never while you're talking.")
                }
                if KokoroVoice.isSupported {
                    Picker(selection: $speechEngine) {
                        Text("Kokoro (natural)").tag("kokoro")
                        Text("System voices").tag("system")
                    } label: {
                        Text("Speech")
                        Text("Kokoro-82M runs on this Mac (a one-time download of about 425 MB). Until it's ready, the system voice speaks.")
                    }
                }
                if Speaker.usesKokoro {
                    LabeledContent("Kokoro") { kokoroStatus }
                    Picker("Voice", selection: $kokoroVoice) {
                        ForEach(KokoroVoice.voices, id: \.id) { voice in Text(voice.name).tag(voice.id) }
                    }
                    .onChange(of: kokoroVoice) { _, _ in Speaker.shared.speak("This is how replies will sound.") }
                } else {
                    Picker("Voice", selection: $speechVoice) {
                        Text("Best installed").tag("")
                        ForEach(voices, id: \.id) { voice in Text(voice.name).tag(voice.id) }
                    }
                    .onChange(of: speechVoice) { _, _ in Speaker.shared.speak("This is how replies will sound.") }
                }
            }
            Toggle(isOn: $doItAuto) {
                Text("Do it runs without asking")
                Text("Commands, AppleScript and changes in your connected apps (Trello, Notion) run straight away. Deleting files, administrator commands, pushing code, installing software and deleting in connected apps still ask.")
            }
            Picker(selection: $doItModel) {
                Text("Sonnet").tag("sonnet")
                Text("Haiku (faster)").tag("haiku")
                Text("Opus").tag("opus")
            } label: {
                Text("“Do it” uses")
                Text("Claude Code acting on your Mac. It asks in the notch before any command that changes something.")
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
        } header: {
            Text("Voice")
        }
    }

    @ViewBuilder private var model: some View {
        switch transcriber.phase {
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 140)
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Getting ready…") }
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.red).lineLimit(1).frame(maxWidth: 200)
                Button("Try again") { download() }
            }
        case .ready, .notDownloaded:
            if transcriber.isAvailable {
                HStack {
                    Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove") {
                        do { try transcriber.remove() } catch { self.error = error.localizedDescription }
                    }
                }
            } else {
                Button("Download (about 500 MB)") { download() }
            }
        }
    }

    @ViewBuilder private var kokoroStatus: some View {
        switch kokoro.phase {
        case .preparing:
            HStack { ProgressView().controlSize(.small); Text(KokoroVoice.isDownloaded ? "Loading…" : "Downloading…") }
        case .ready:
            HStack {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Remove") { Task { try? await kokoro.remove() } }
            }
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.red).lineLimit(1).frame(maxWidth: 200)
                Button("Try again") { Task { try? await kokoro.prepare() } }
            }
        case .notDownloaded:
            Button(KokoroVoice.isDownloaded ? "Load" : "Download (about 425 MB)") { Task { try? await kokoro.prepare() } }
        }
    }

    private func download() {
        error = nil
        Task { try? await transcriber.prepare() }
    }
}
