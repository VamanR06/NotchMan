import FluidAudio
import Foundation
import os

/// Speech to text on this Mac: NVIDIA's Parakeet TDT 0.6b v3, run on the Neural Engine through FluidAudio. The model
/// (about 500 MB) downloads once, to ~/Library/Application Support/FluidAudio, and is then kept loaded.
@MainActor @Observable
public final class Transcriber {
    public static let shared = Transcriber()

    public enum Phase: Equatable {
        /// Not on this Mac yet.
        case notDownloaded
        /// Downloading (0…1), then compiling for this Mac.
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    public private(set) var phase: Phase
    @ObservationIgnored private var manager: AsrManager?
    @ObservationIgnored private var preparing: Task<AsrManager, Error>?
    @ObservationIgnored private let log = Logger(subsystem: "com.notchman", category: "voice")

    static let version = AsrModelVersion.v3

    public init() {
        phase = .notDownloaded
    }

    /// On this Mac (whether or not it's loaded yet).
    public var isAvailable: Bool { manager != nil || Self.isDownloaded }

    public static var modelFolder: URL { AsrModels.defaultCacheDirectory(for: version) }

    public static var isDownloaded: Bool {
        AsrModels.modelsExist(at: modelFolder, version: version)
    }

    /// Downloads (if needed) and loads the model; cheap once it's ready.
    @discardableResult
    public func prepare() async throws -> AsrManager {
        if let manager { return manager }
        if let preparing { return try await preparing.value }
        let downloaded = Self.isDownloaded
        phase = downloaded ? .loading : .downloading(0)
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                guard let self, case .downloading = self.phase else { return }
                self.phase = fraction >= 1 ? .loading : .downloading(fraction)
            }
        }
        let task = Task.detached { () throws -> AsrManager in  // off the main thread: loading is slow
            let models = try await AsrModels.downloadAndLoad(version: Self.version) { progress in
                report(progress.fractionCompleted)
            }
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return manager
        }
        preparing = task
        do {
            let manager = try await task.value
            self.manager = manager
            phase = .ready
            preparing = nil
            return manager
        } catch {
            preparing = nil
            phase = .failed(error.localizedDescription)
            log.error("Voice model failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Speech from across the room, brought up to the level of speech close by (never turned down).
    nonisolated static func leveled(_ samples: [Float], target: Float = 0.06, most: Float = 12) -> [Float] {
        let rms = VoiceCapture.rms(samples)
        guard rms > 0.0005, rms < target else { return samples }
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let gain = min(target / rms, most, 0.95 / max(peak, 0.001))
        return gain > 1 ? samples.map { $0 * gain } : samples
    }

    /// Text for 16 kHz mono samples. Clips shorter than a quarter second come back empty.
    public func transcribe(_ samples: [Float]) async throws -> String {
        guard samples.count >= Int(VoiceCapture.sampleRate / 4) else { return "" }
        let manager = try await prepare()
        // The model wants at least a second; pad short clips with silence.
        var padded = Self.leveled(samples)
        let minimum = Int(VoiceCapture.sampleRate)
        if padded.count < minimum { padded += [Float](repeating: 0, count: minimum - padded.count) }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(padded, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Deletes the downloaded model.
    public func remove() throws {
        manager = nil
        preparing?.cancel()
        preparing = nil
        if FileManager.default.fileExists(atPath: Self.modelFolder.path) {
            try FileManager.default.removeItem(at: Self.modelFolder)
        }
        phase = .notDownloaded
    }
}
