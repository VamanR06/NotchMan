@preconcurrency import AVFoundation
import Foundation
import os

/// The microphone while you hold the talk key: 16 kHz mono samples for the transcriber, and a level for the meter.
/// Push-to-talk marks the end of what you said, so there's no voice-activity detection; a short tail after release
/// keeps the last word.
@MainActor @Observable
public final class VoiceCapture {
    /// 0…1, smoothed, for the level bars.
    public private(set) var level: Double = 0
    public private(set) var isRecording = false

    public nonisolated static let sampleRate = 16_000.0
    /// Longest clip kept (seconds); anything after is dropped.
    public static let maxSeconds = 60.0

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let buffer = SampleBuffer()
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "voice")

    public init() {}

    public enum CaptureError: LocalizedError {
        case denied, noInput, failed(String)
        public var errorDescription: String? {
            switch self {
            case .denied: "NotchMan isn't allowed to use the microphone. Allow it in System Settings → Privacy & Security → Microphone."
            case .noInput: "No microphone found."
            case .failed(let reason): "Couldn't start the microphone: \(reason)"
            }
        }
    }

    /// Asks for the microphone the first time; false if it was refused.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public func start() async throws {
        guard !isRecording else { return }
        guard await Self.requestAccess() else { throw CaptureError.denied }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1,
                                         interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw CaptureError.failed("unsupported input format")
        }
        buffer.reset()
        let sink = buffer
        let maxSamples = Int(Self.sampleRate * Self.maxSeconds)
        let tap = Self.tap(converter: converter, target: target, sink: sink, limit: maxSamples) { [weak self] rms in
            guard let self else { return }
            // Speech sits around 0.02–0.2 RMS; spread that over the meter, rising fast and falling slowly.
            let scaled = min(1, sqrt(Double(rms)) * 2.2)
            self.level = scaled > self.level ? scaled : self.level * 0.8 + scaled * 0.2
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: tap)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureError.failed(error.localizedDescription)
        }
        isRecording = true
    }

    /// Keeps listening for `tail` seconds (the end of the last word), then stops and returns everything heard.
    public func stop(tail: Double = 0.3) async -> [Float] {
        guard isRecording else { return [] }
        if tail > 0 { try? await Task.sleep(for: .seconds(tail)) }
        return cancel()
    }

    /// Stops at once; returns what was heard.
    /// What's been heard so far, while still recording (for the live transcript).
    public func soFar() -> [Float] { buffer.peek() }

    @discardableResult
    public func cancel() -> [Float] {
        guard isRecording else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
        level = 0
        return buffer.take()
    }

    /// The tap block, made outside the main actor: AVAudioEngine calls it on its own audio queue, and a closure
    /// written inside a main-actor method would be checked for the main actor there and crash.
    nonisolated static func tap(converter: AVAudioConverter, target: AVAudioFormat, sink: SampleBuffer, limit: Int,
                                level: @escaping @MainActor @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let converter = converter
        return { pcm, _ in
            let samples = convert(pcm, with: converter, to: target)
            sink.append(samples, limit: limit)
            let rms = rms(samples)
            Task { @MainActor in level(rms) }
        }
    }

    nonisolated static func convert(_ pcm: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                    to format: AVAudioFormat) -> [Float] {
        let ratio = format.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        // The input block runs synchronously inside `convert`; it hands over `pcm` once.
        final class Fed: @unchecked Sendable { var done = false }
        let fed = Fed()
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed.done {
                status.pointee = .noDataNow
                return nil
            }
            fed.done = true
            status.pointee = .haveData
            return pcm
        }
        guard error == nil, let channel = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
    }

    nonisolated static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
    }
}

/// Samples from the audio thread, read on the main actor.
final class SampleBuffer: @unchecked Sendable {
    private var samples: [Float] = []
    private let lock = NSLock()

    func append(_ more: [Float], limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        let room = limit - samples.count
        if room > 0 { samples += more.prefix(room) }
    }

    func take() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let taken = samples
        samples = []
        return taken
    }

    func reset() { _ = take() }

    /// Everything so far, without taking it.
    func peek() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}
