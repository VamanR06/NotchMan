@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import os

/// Listens all the time (when you turn it on) for speech, on this Mac: Silero voice-activity detection (through
/// FluidAudio) finds where each phrase starts and ends, and each finished phrase is handed to `onPhrase` (16 kHz
/// samples) for transcription. Nothing is kept or sent anywhere; the engine only acts on phrases that start with the
/// wake word.
@MainActor @Observable
public final class WakeListener {
    public static let shared = WakeListener()

    public private(set) var isRunning = false
    /// 0…1, for the level meter while it waits for a request.
    public private(set) var level: Double = 0
    /// A phrase finished (its number, and 16 kHz mono samples). `continues`: it was cut because it ran long, and you
    /// were still talking; phrase number + 1 carries on from it.
    @ObservationIgnored public var onPhrase: (Int, [Float], Bool) -> Void = { _, _, _ in }
    /// A phrase started (its number), before any of it can be transcribed.
    @ObservationIgnored public var onStart: (Int) -> Void = { _ in }
    /// A phrase still being spoken, so far (about every half second): for the live transcript, and to hear the
    /// wake word while NotchMan is talking.
    @ObservationIgnored public var onPartial: (Int, [Float]) -> Void = { _, _ in }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var feed: AsyncStream<[Float]>.Continuation?
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "voice")

    public init() {}

    public func start() async throws {
        guard !isRunning else { return }
        guard await VoiceCapture.requestAccess() else { throw VoiceCapture.CaptureError.denied }
        // Silero's usual threshold (FluidAudio's default of 0.85 misses quieter, farther-away speech and chops
        // sentences where its confidence dips).
        let vad = try await Task.detached { try await VadManager(config: VadConfig(defaultThreshold: 0.5)) }.value
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceCapture.CaptureError.noInput }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: VoiceCapture.sampleRate,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw VoiceCapture.CaptureError.failed("unsupported input format")
        }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(64))
        feed = continuation
        input.installTap(onBus: 0, bufferSize: 4096, format: format,
                         block: Self.tap(converter: converter, target: target, feed: continuation))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw VoiceCapture.CaptureError.failed(error.localizedDescription)
        }
        isRunning = true
        worker = Task.detached { [weak self] in
            await Self.segment(stream, vad: vad,
                               level: { rms in Task { @MainActor in self?.update(level: rms) } },
                               start: { id in Task { @MainActor in self?.onStart(id) } },
                               partial: { id, samples in Task { @MainActor in self?.onPartial(id, samples) } },
                               phrase: { id, samples, continues in
                                   Task { @MainActor in self?.onPhrase(id, samples, continues) }
                               })
        }
        log.notice("Listening for the wake word")
    }

    public func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        feed?.finish()
        feed = nil
        worker?.cancel()
        worker = nil
        isRunning = false
        level = 0
    }

    private func update(level rms: Float) {
        let scaled = min(1, sqrt(Double(rms)) * 2.2)
        level = scaled > level ? scaled : level * 0.8 + scaled * 0.2
    }

    /// Made outside the main actor: AVAudioEngine calls the tap on its audio queue.
    nonisolated static func tap(converter: AVAudioConverter, target: AVAudioFormat,
                                feed: AsyncStream<[Float]>.Continuation) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let converter = converter
        return { pcm, _ in
            feed.yield(VoiceCapture.convert(pcm, with: converter, to: target))
        }
    }

    /// How phrases are cut: a phrase is at least 0.25 s, keeps 0.25 s of audio either side, and ends after
    /// `minSilence` of quiet. FluidAudio asserts the padding is no longer than the shortest phrase (a debug build
    /// traps otherwise).
    nonisolated static func segmentation(minSilence: Double = 0.8) -> VadSegmentationConfig {
        // No cap of the detector's own: a long request is cut into pieces by `PhraseCutter` instead, which carries on
        // without a gap (the detector's cap ended the speech, losing words until it heard a new start).
        VadSegmentationConfig(minSpeechDuration: 0.25, minSilenceDuration: minSilence, maxSpeechDuration: 600,
                              speechPadding: 0.25)
    }

    /// Cuts the stream into phrases: VAD over 4096-sample chunks, through `PhraseCutter`.
    nonisolated static func segment(_ stream: AsyncStream<[Float]>, vad: VadManager, minSilence: Double = 0.8,
                                    level: @escaping @Sendable (Float) -> Void,
                                    start: @escaping @Sendable (Int) -> Void = { _ in },
                                    partial: @escaping @Sendable (Int, [Float]) -> Void = { _, _ in },
                                    phrase: @escaping @Sendable (Int, [Float], Bool) -> Void) async {
        let chunkSize = VadManager.chunkSize
        let config = segmentation(minSilence: minSilence)
        var state = await vad.makeStreamState()
        var pending: [Float] = []
        var cutter = PhraseCutter()
        for await samples in stream {
            pending += samples
            while pending.count >= chunkSize {
                let chunk = Array(pending.prefix(chunkSize))
                pending.removeFirst(chunkSize)
                level(VoiceCapture.rms(chunk))
                guard let result = try? await vad.processStreamingChunk(chunk, state: state, config: config) else { continue }
                state = result.state
                for output in cutter.feed(chunk, starts: result.event?.isStart == true, ends: result.event?.isEnd == true) {
                    switch output {
                    case .start(let id): start(id)
                    case .partial(let id, let samples): partial(id, samples)
                    case .phrase(let id, let samples, let continues): phrase(id, samples, continues)
                    }
                }
            }
        }
    }
}

/// Turns voice-activity events into phrases. A phrase keeps a chunk of audio from before it started (the first
/// syllable of "Scott") and ends when the detector says the speech did. One that runs past `maxSamples` without a
/// pause is handed over in pieces so it can be transcribed as you go: the piece is marked `continues`, and the next
/// phrase starts at once with the very next chunk (the detector hears the same speech going on, so no new start
/// comes from it). Before, the speech after the cut was dropped until you paused, and the request ended there.
public struct PhraseCutter {
    public enum Output: Equatable {
        case start(Int)
        /// A phrase in progress so far, about every half second.
        case partial(Int, [Float])
        /// A finished phrase; `continues` when it was cut mid-speech and phrase `id + 1` carries on from it.
        case phrase(Int, [Float], continues: Bool)
    }

    let maxSamples: Int
    private var previous: [Float] = []
    private var current: [Float]?
    private var number = 0
    private var chunksInPhrase = 0

    public init(maxSamples: Int = Int(VoiceCapture.sampleRate * 12)) {
        self.maxSamples = maxSamples
    }

    public mutating func feed(_ chunk: [Float], starts: Bool, ends: Bool) -> [Output] {
        var out: [Output] = []
        if current != nil {
            current! += chunk
            chunksInPhrase += 1
        }
        if starts, current == nil {
            number += 1
            chunksInPhrase = 1
            current = previous + chunk
            out.append(.start(number))
        } else if ends, let finished = current {
            current = nil
            out.append(.phrase(number, finished, continues: false))
        }
        // Long enough: hand it over even without a pause, and carry straight on in the next phrase.
        if let ongoing = current, ongoing.count > maxSamples {
            out.append(.phrase(number, ongoing, continues: true))
            number += 1
            current = []
            chunksInPhrase = 0
        }
        if let ongoing = current, chunksInPhrase > 0, chunksInPhrase.isMultiple(of: 2) {
            out.append(.partial(number, ongoing))
        }
        previous = chunk
        return out
    }
}

