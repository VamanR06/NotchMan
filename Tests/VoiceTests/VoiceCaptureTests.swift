import AVFoundation
import Testing
@testable import Voice

@Suite struct VoiceCaptureTests {
    @Test func bufferStopsAtItsLimit() {
        let buffer = SampleBuffer()
        buffer.append([1, 2, 3], limit: 5)
        buffer.append([4, 5, 6], limit: 5)
        #expect(buffer.take() == [1, 2, 3, 4, 5])
        #expect(buffer.take().isEmpty, "taking empties it")
    }

    /// AVAudioEngine calls the tap on its own audio queue; a main-actor tap crashed there (1.8.0 before release).
    @Test func theTapRunsOffTheMainActor() async throws {
        let source = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1,
                                                interleaved: false))
        let target = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1,
                                                interleaved: false))
        let converter = try #require(AVAudioConverter(from: source, to: target))
        let sink = SampleBuffer()
        let tap = VoiceCapture.tap(converter: converter, target: target, sink: sink, limit: 100_000) { _ in }
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800))
        pcm.frameLength = 4800
        nonisolated(unsafe) let block = tap
        nonisolated(unsafe) let buffer = pcm
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue(label: "audio").async {
                for _ in 0..<3 { block(buffer, AVAudioTime(sampleTime: 0, atRate: 48_000)) }
                done.resume()
            }
        }
        #expect(sink.take().count > 3000)
    }

    /// FluidAudio asserts its rules when the settings are made; breaking one crashed NotchMan at launch.
    @Test func phraseCuttingSettingsAreValid() {
        let config = WakeListener.segmentation()
        #expect(config.speechPadding <= config.minSpeechDuration)
        #expect(config.minSilenceDuration <= config.maxSpeechDuration)
        #expect(config.minSpeechDuration <= config.maxSpeechDuration)
    }

    /// Talking past the length limit without a pause: the speech after the cut used to be dropped (the detector
    /// never says "start" again while you keep talking), so a long request ended mid-sentence.
    @Test func aLongPhraseIsCutIntoPiecesThatCarryOn() {
        var cutter = PhraseCutter(maxSamples: 10)
        let chunk: [Float] = [1, 1, 1, 1]
        var outputs: [PhraseCutter.Output] = []
        outputs += cutter.feed([0, 0, 0, 0], starts: false, ends: false)
        outputs += cutter.feed(chunk, starts: true, ends: false)    // phrase 1: 8 samples (with the one before)
        outputs += cutter.feed(chunk, starts: false, ends: false)   // 12: over the limit, cut
        outputs += cutter.feed(chunk, starts: false, ends: false)   // phrase 2 carries on, no new start event
        outputs += cutter.feed(chunk, starts: false, ends: false)
        outputs += cutter.feed(chunk, starts: false, ends: true)    // you stop: phrase 2 ends
        let phrases = outputs.compactMap { output -> (Int, Int, Bool)? in
            if case .phrase(let id, let samples, let continues) = output { return (id, samples.count, continues) }
            return nil
        }
        #expect(phrases.count == 2)
        #expect(phrases[0] == (1, 12, true), "cut while talking, and marked as going on")
        #expect(phrases[1] == (2, 12, false), "nothing said after the cut is lost")
        #expect(outputs.first == .start(1))
        #expect(!outputs.contains(.start(2)), "the next piece needs no start of its own")
    }

    @Test func aPauseEndsAPhraseAndTheNextStartsFresh() {
        var cutter = PhraseCutter(maxSamples: 100)
        let chunk: [Float] = [1, 1]
        var outputs: [PhraseCutter.Output] = []
        outputs += cutter.feed(chunk, starts: true, ends: false)
        outputs += cutter.feed(chunk, starts: false, ends: true)
        outputs += cutter.feed([0, 0], starts: false, ends: false)  // quiet: nothing
        outputs += cutter.feed(chunk, starts: true, ends: false)
        #expect(outputs.contains(.phrase(1, [1, 1, 1, 1], continues: false)))
        #expect(outputs.last == .start(2))
    }

    @Test func convertsToSixteenKilohertzMono() throws {
        let source = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2,
                                                interleaved: false))
        let target = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1,
                                                interleaved: false))
        let converter = try #require(AVAudioConverter(from: source, to: target))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800))
        pcm.frameLength = 4800
        for channel in 0..<2 {
            for frame in 0..<4800 { pcm.floatChannelData![channel][frame] = 0.5 }
        }
        // The resampler holds back a few frames each time and hands them over with the next buffer.
        let samples = (0..<10).flatMap { _ in VoiceCapture.convert(pcm, with: converter, to: target) }
        #expect(abs(samples.count - 16_000) < 400, "a second at 16 kHz, got \(samples.count)")
        #expect(VoiceCapture.rms([0.5, -0.5]) == 0.5)
    }
}

@Suite struct LevelingTests {
    @Test func quietSpeechIsBroughtUpAndLoudIsLeftAlone() {
        let quiet = (0..<1600).map { Float(sin(Double($0) / 5)) * 0.01 }
        #expect(VoiceCapture.rms(Transcriber.leveled(quiet)) > 0.05)
        let loud = quiet.map { $0 * 40 }
        #expect(Transcriber.leveled(loud) == loud)
        let silence = [Float](repeating: 0.0001, count: 1600)
        #expect(Transcriber.leveled(silence) == silence, "silence isn't turned into noise")
    }
}
