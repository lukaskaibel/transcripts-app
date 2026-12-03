import AVFoundation
import Foundation
import os
import Testing
@testable import TranscriptsKit

/// A sine tone of `seconds` at 16 kHz.
private func tone(seconds: Double, frequency: Float = 440, amplitude: Float = 0.3) -> [Float] {
    let count = SpeechAudio.samples(seconds)
    return (0..<count).map { amplitude * sin(2 * .pi * frequency * Float($0) / Float(SpeechAudio.sampleRate)) }
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TranscriptsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct AudioTests {
    @Test func meterLevelSpansSilenceToLoud() {
        #expect(SpeechAudio.meterLevel([Float](repeating: 0, count: 1600)) == 0)
        #expect(SpeechAudio.meterLevel(tone(seconds: 0.1, amplitude: 0.9)) == 1)
        let quiet = SpeechAudio.meterLevel(tone(seconds: 0.1, amplitude: 0.01))
        #expect(quiet > 0 && quiet < 0.6)
    }

    @Test func recordingFileReadsBackWhatWasWritten() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tone.caf")
        let samples = tone(seconds: 1.5)
        let writer = try AudioFileWriter(url: url)
        // Written in pieces, like a recording.
        for start in stride(from: 0, to: samples.count, by: 1000) {
            try writer.write(Array(samples[start..<min(start + 1000, samples.count)]))
        }
        writer.close()

        let loaded = try SpeechAudio.load(url)
        #expect(loaded.count == samples.count)
        #expect(abs(SpeechAudio.rms(loaded) - SpeechAudio.rms(samples)) < 0.01)
        #expect(abs(SpeechAudio.duration(of: url) - 1.5) < 0.01)
    }

    @Test func resamplerTurns48kStereoInto16kMono() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let resampler = try StreamingResampler(from: format)
        var total = 0
        for _ in 0..<10 {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            buffer.frameLength = 4800
            for channel in 0..<2 {
                for i in 0..<4800 { buffer.floatChannelData![channel][i] = 0.3 * sin(Float(i) * 0.05) }
            }
            total += resampler.convert(buffer).count
        }
        total += resampler.flush().count
        // One second at 48 kHz is one second at 16 kHz.
        #expect(abs(total - 16_000) < 200)
    }

    /// The built-in microphone of a MacBook shows as three single microphones while another app (a call in the
    /// browser) uses Apple's voice processing: channels without a place in a speaker layout, which Apple's converter
    /// turned into exact zeros, so a whole call recorded nothing from the user.
    @Test func resamplerMixesChannelsWithoutSpeakerLayout() throws {
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3)!
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        #expect(format.channelCount == 3)
        let resampler = try StreamingResampler(from: format)
        var output: [Float] = []
        for _ in 0..<10 {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            buffer.frameLength = 4800
            for channel in 0..<3 {
                for i in 0..<4800 { buffer.floatChannelData![channel][i] = 0.3 * sin(Float(i) * 0.05) }
            }
            output += resampler.convert(buffer)
        }
        output += resampler.flush()
        #expect(abs(output.count - 16_000) < 200)
        // The same tone in every channel comes out as that tone: about 0.3 / √2.
        #expect(abs(SpeechAudio.rms(output[1600...]) - 0.212) < 0.02)
    }

    @Test func theBuiltInMicrophonesAreMadeLouderWithoutClipping() {
        var samples: [Float] = [0, 0.01, -0.02, 0.2, -0.5]
        MicrophoneCapture.amplify(&samples, by: 10)
        // Quiet speech just gets louder.
        #expect(samples[0] == 0)
        #expect(abs(samples[1] - 0.1) < 1e-6)
        #expect(abs(samples[2] + 0.2) < 1e-6)
        // What would go past full scale bends under it, keeping its sign and order.
        #expect(samples[3] > 0.9 && samples[3] <= 1)
        #expect(samples[4] <= -samples[3] && samples[4] >= -1)
    }

    @Test func aSilentMicrophoneIsRestartedLessOftenEachTime() {
        #expect(MicrophoneCapture.silentRestartDelay(after: 0) == 3)
        #expect(MicrophoneCapture.silentRestartDelay(after: 1) == 6)
        #expect(MicrophoneCapture.silentRestartDelay(after: 9) == 60)
    }

    @Test func aRecordingFileIsCutInPlace() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cut-test-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AudioFileWriter(url: url)
        try writer.write(tone(seconds: 3))
        writer.close()
        try AudioFileWriter.cut(url, to: 1.25)
        #expect(abs(SpeechAudio.duration(of: url) - 1.25) < 0.001)
        #expect(SpeechAudio.rms(try SpeechAudio.load(url)) > 0.1)
        // Cutting past the end leaves it as it is.
        try AudioFileWriter.cut(url, to: 9)
        #expect(abs(SpeechAudio.duration(of: url) - 1.25) < 0.001)
    }

    @Test func interleavedChannelsAreMixedToo() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buffer.frameLength = 4
        // Left 0.4, right 0: the mix is 0.2 throughout.
        for frame in 0..<4 {
            buffer.floatChannelData![0][frame * 2] = 0.4
            buffer.floatChannelData![0][frame * 2 + 1] = 0
        }
        let resampler = try StreamingResampler(from: format)
        #expect(resampler.convert(buffer) == [0.2, 0.2, 0.2, 0.2])
    }

    /// A compressed file of `seconds` of tone with `fraction` of its audio data overwritten from the middle on, as a
    /// video from a meeting app can have a stretch that Core Audio won't decode.
    private func damagedFile(in folder: URL, seconds: Double, fraction: Double) throws -> URL {
        let url = folder.appendingPathComponent("damaged.m4a")
        let writer = try AudioFileWriter(url: url, encoding: .aac)
        try writer.write(tone(seconds: seconds))
        writer.close()
        var data = try Data(contentsOf: url)
        let audio = try #require(data.range(of: Data("mdat".utf8))).upperBound
        let start = audio + (data.count - audio) / 3
        for index in start..<min(data.count, start + Int(Double(data.count - audio) * fraction)) { data[index] = 0xFF }
        try data.write(to: url)
        return url
    }

    @Test func aDamagedStretchIsReadAsSilenceOfItsLength() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try damagedFile(in: folder, seconds: 20, fraction: 0.02)

        let reader = try AudioFileReader(url: url)
        var samples: [Float] = []
        while let piece = try reader.next() { samples += piece }

        // All of it, at its time: the damage is silence, the tone goes on after it.
        #expect(abs(SpeechAudio.seconds(samples.count) - 20) < 0.1)
        #expect(reader.damaged > 0.1 && reader.damaged < 2, "\(reader.damaged) s damaged")
        let seconds = (0..<20).map { SpeechAudio.rms(samples[SpeechAudio.samples(Double($0))..<SpeechAudio.samples(Double($0) + 1)]) }
        #expect(seconds.filter { $0 > 0.15 }.count >= 17, "\(seconds)")
        #expect(seconds.contains { $0 < 0.15 }, "the damage is silent")
        #expect(SpeechAudio.rms(samples[SpeechAudio.samples(18)...]) > 0.15)
    }

    @Test func aFileMostlyDamagedIsNotRead() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try damagedFile(in: folder, seconds: 20, fraction: 0.6)
        #expect(throws: (any Error).self) { try SpeechAudio.load(url) }
    }

    @Test func aLineIsCutToWhereItsVoiceIs() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("system.caf")
        // "Ähm," at 2–3 s, then a line that runs on over near silence, as the speech model's last word does, with a
        // click at 8 s.
        let quiet = tone(seconds: 10, amplitude: 0.0005)
        let click = SpeechAudio.samples(5)
        let samples = [Float](repeating: 0, count: SpeechAudio.samples(2)) + tone(seconds: 1)
            + quiet[..<click] + tone(seconds: 0.1, amplitude: 0.2) + quiet[(click + SpeechAudio.samples(0.1))...]
        let writer = try AudioFileWriter(url: url)
        try writer.write(samples)
        writer.close()

        let span = AudibleSpan.of(1.5...13, in: url)
        #expect(abs(span.lowerBound - 1.85) < 0.1)
        #expect(abs(span.upperBound - 3.35) < 0.1)
        // Quiet throughout, or unreadable: the line as it is.
        #expect(AudibleSpan.of(8.5...12, in: url) == 8.5...12)
        #expect(AudibleSpan.of(1...2, in: folder.appendingPathComponent("missing.caf")) == 1...2)
    }

    @Test func fileSourcePlaysEverySampleOnce() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tone.caf")
        let samples = tone(seconds: 2)
        let writer = try AudioFileWriter(url: url)
        try writer.write(samples)
        writer.close()

        let source = try FileAudioSource(url: url, speed: 200)
        #expect(abs(source.duration - 2) < 0.01)
        let received = OSAllocatedUnfairLock(initialState: [Float]())
        source.onSamples = { chunk in received.withLock { $0 += chunk } }
        await withCheckedContinuation { continuation in
            source.onFinished = { continuation.resume() }
            try? source.start()
        }
        #expect(received.withLock { $0.count } == samples.count)
    }
}

@Suite(.serialized) struct AudioArchiverTests {
    @Test func compressingKeepsTheLengthAndDropsTheRecordingFile() throws {
        let root = try temporaryFolder()
        AppPaths.overrideRoot = root
        defer {
            AppPaths.overrideRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        let meetingId = "archive-test"
        let raw = AppPaths.rawFile(for: meetingId, channel: .microphone)
        let writer = try AudioFileWriter(url: raw)
        try writer.write(tone(seconds: 10))
        writer.close()
        #expect(AudioArchiver.hasAudio(meetingId: meetingId))

        try AudioArchiver.compress(meetingId: meetingId)

        let compressed = AppPaths.audioFile(for: meetingId, channel: .microphone)
        #expect(!FileManager.default.fileExists(atPath: raw.path))
        #expect(abs(SpeechAudio.duration(of: compressed) - 10) < 0.1)
        #expect(AppPaths.existingAudio(for: meetingId, channel: .microphone) == compressed)
        let size = (try FileManager.default.attributesOfItem(atPath: compressed.path)[.size] as? Int) ?? .max
        // At most a third of the 16-bit original (a fixed header makes short files relatively larger).
        #expect(size < 10 * 16_000 * 2 / 3, "compressed to \(size) bytes")

        AudioArchiver.deleteAudio(meetingId: meetingId)
        #expect(!AudioArchiver.hasAudio(meetingId: meetingId))
    }
}

@Suite struct SystemAudioTests {
    @Test func theTapsBuffersAreTheLastOnes() {
        // With voice processing on somewhere, the speakers bring a 6-channel echo reference stream into the
        // aggregate, ahead of the tap's stereo stream.
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 6, mDataByteSize: 6 * 4 * 512, mData: nil)
        list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 2 * 4 * 512, mData: nil)
        #expect(SystemAudioCapture.tapBuffers(list, count: 1)?.map(\.mNumberChannels) == [2])
        #expect(SystemAudioCapture.tapBuffers(list, count: 2)?.map(\.mNumberChannels) == [6, 2])
        #expect(SystemAudioCapture.tapBuffers(list, count: 3) == nil)

        let alone = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(alone.unsafeMutablePointer) }
        alone[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 2 * 4 * 512, mData: nil)
        #expect(SystemAudioCapture.tapBuffers(alone, count: 1)?.map(\.mNumberChannels) == [2])
    }
}
