@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import os

/// Spoken replies with Kokoro-82M (the voice claude-notch uses), on this Mac through FluidAudio's Core ML port.
/// The model (about 425 MB) downloads once to ~/Library/Application Support/NotchMan/Kokoro, then stays loaded.
@MainActor @Observable
public final class KokoroVoice {
    public static let shared = KokoroVoice()
    public static let voiceKey = "voice.kokoroVoice"
    static let readyKey = "voice.kokoroDownloaded"

    /// English voices published for Kokoro ANE v3: (id, name).
    public static let voices: [(id: String, name: String)] = [
        ("af_heart", "Heart"), ("af_bella", "Bella"), ("am_michael", "Michael"), ("am_adam", "Adam"),
    ]

    public enum Phase: Equatable {
        case notDownloaded, preparing, ready
        case failed(String)
    }

    public private(set) var phase: Phase = .notDownloaded
    @ObservationIgnored private var manager: KokoroAneManager?
    @ObservationIgnored private var preparing: Task<KokoroAneManager, Error>?
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private var format: AVAudioFormat?
    /// Bumped by every speak and stop, so a reply that finishes synthesizing late doesn't play over a newer one.
    @ObservationIgnored private var generation = 0
    /// The sentences queued by `enqueue`, synthesized one after another while the earlier ones play.
    @ObservationIgnored private var chain: Task<Void, Never>?

    /// Loaded and able to speak now.
    public var isReady: Bool { manager != nil }
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "voice")

    public init() {}

    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "NotchMan/Kokoro", directoryHint: .isDirectory)
    }

    /// Kokoro ANE v3 needs macOS 15.
    public static var isSupported: Bool {
        if #available(macOS 15, *) { return true }
        return false
    }

    /// Downloaded before (it may not be loaded yet).
    public static var isDownloaded: Bool {
        UserDefaults.standard.bool(forKey: readyKey) && FileManager.default.fileExists(atPath: folder.path)
    }

    public static var voice: String {
        UserDefaults.standard.string(forKey: voiceKey) ?? "af_heart"
    }

    /// Downloads (the first time) and loads the model, and warms it up.
    @discardableResult
    public func prepare() async throws -> KokoroAneManager {
        if let manager { return manager }
        if let preparing { return try await preparing.value }
        guard Self.isSupported else { throw CocoaError(.featureUnsupported) }
        phase = .preparing
        let folder = Self.folder
        let voice = Self.voice
        // Off the main thread: making the manager loads Core ML models synchronously.
        let task = Task.detached { () throws -> KokoroAneManager in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manager = KokoroAneManager(defaultVoice: voice, directory: folder, version: .v3)
            try await manager.initialize(preloadVoices: [voice], prewarm: .stages)
            return manager
        }
        preparing = task
        do {
            let manager = try await task.value
            self.manager = manager
            preparing = nil
            phase = .ready
            UserDefaults.standard.set(true, forKey: Self.readyKey)
            return manager
        } catch {
            preparing = nil
            phase = .failed(error.localizedDescription)
            log.error("Kokoro failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// 24 kHz mono samples for `text`.
    public func synthesize(_ text: String, voice: String = KokoroVoice.voice) async throws -> [Float] {
        let manager = try await prepare()
        return try await manager.synthesizeDetailed(text: text, voice: voice).samples
    }

    /// Says `text`; false if Kokoro isn't ready (the caller falls back to the system voice). `started` gets the audio's
    /// length as it begins to play; `finished` is called when it has played to the end (not when stopped).
    @discardableResult
    public func speak(_ text: String, started: @escaping @MainActor (Double) -> Void = { _ in },
                      finished: @escaping @MainActor () -> Void = {}) -> Bool {
        guard manager != nil else { return false }
        stop()
        let turn = generation
        Task { [weak self] in
            guard let self else { return }
            do {
                let samples = try await self.synthesize(text)
                guard turn == self.generation else { return }
                try self.play(samples, interrupting: true) { [weak self] in
                    guard let self, turn == self.generation else { return }
                    finished()
                }
                started(Double(samples.count) / Double(KokoroAneConstants.sampleRate))
            } catch {
                self.log.error("Kokoro couldn't speak: \(error.localizedDescription, privacy: .public)")
                finished()
            }
        }
        return true
    }

    public func stop() {
        generation += 1
        chain = nil
        if player.isPlaying { player.stop() }
    }

    /// Adds `text` (a sentence) after whatever is playing or queued: it's synthesized as soon as the one before it
    /// is, so the next sentence is ready while this one plays. `scheduled` gets its length once it's queued to
    /// play; `finished` is called when it has played (not when stopped).
    public func enqueue(_ text: String, scheduled: @escaping @MainActor (Double) -> Void = { _ in },
                        finished: @escaping @MainActor () -> Void = {}) {
        let turn = generation
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            guard let self, turn == self.generation else { return }
            do {
                let samples = try await self.synthesize(text)
                guard turn == self.generation else { return }
                try self.play(samples, interrupting: false) { [weak self] in
                    guard let self, turn == self.generation else { return }
                    finished()
                }
                scheduled(Double(samples.count) / Double(KokoroAneConstants.sampleRate))
            } catch {
                self.log.error("Kokoro couldn't speak: \(error.localizedDescription, privacy: .public)")
                finished()
            }
        }
    }

    public var isSpeaking: Bool { player.isPlaying }

    private func play(_ samples: [Float], interrupting: Bool, finished: @escaping @MainActor () -> Void) throws {
        guard !samples.isEmpty else { return }
        let format = try playbackFormat()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        if !engine.isRunning { try engine.start() }
        player.scheduleBuffer(buffer, at: nil, options: interrupting ? .interrupts : [],
                              completionCallbackType: .dataPlayedBack) { type in
            guard type == .dataPlayedBack else { return }
            Task { @MainActor in finished() }
        }
        player.play()
    }

    private func playbackFormat() throws -> AVAudioFormat {
        if let format { return format }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(KokoroAneConstants.sampleRate),
                                         channels: 1, interleaved: false) else { throw CocoaError(.featureUnsupported) }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        self.format = format
        return format
    }

    /// Deletes the downloaded model.
    public func remove() async throws {
        stop()
        await manager?.cleanup()
        manager = nil
        preparing?.cancel()
        preparing = nil
        UserDefaults.standard.removeObject(forKey: Self.readyKey)
        if FileManager.default.fileExists(atPath: Self.folder.path) {
            try FileManager.default.removeItem(at: Self.folder)
        }
        phase = .notDownloaded
    }
}
