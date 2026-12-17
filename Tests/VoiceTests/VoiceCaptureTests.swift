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
