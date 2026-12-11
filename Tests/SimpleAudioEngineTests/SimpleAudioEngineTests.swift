import Foundation
import Testing
@testable import SimpleAudioCore
@testable import SimpleAudioEngine

@Suite("SimpleAudioEngine Tests")
@MainActor
struct SimpleAudioEngineTests {
    @Test("Synthetic audio generation, WaveformCache peak+RMS, and silence detection")
    func testWaveformAndAnalysis() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("EngineTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let wavURL = tmp.appendingPathComponent("test.wav")
        try SyntheticAudio.writeSpeechCadenceWAV(to: wavURL, duration: 3.0)

        let cache = WaveformCache()
        let wave = cache.load(url: wavURL)
        #expect(wave != nil)
        #expect((wave?.duration ?? 0) > 2.9)
        #expect(!(wave?.peaks.isEmpty ?? true))
        #expect(!(wave?.rms.isEmpty ?? true))

        let pcm = cache.pcm(for: wavURL)
        #expect(pcm != nil)
        if let pcm {
            let silences = AudioAnalysis.detectSilences(in: pcm, thresholdDB: -38, minDuration: 0.12)
            #expect(!silences.isEmpty)
            let lufs = AudioAnalysis.measureIntegratedLUFS(left: pcm.left, right: pcm.right, sampleRate: pcm.sampleRate)
            #expect(lufs > -50 && lufs < 0)
        }
    }

    @Test("Multi-format audio export (WAV, AIFF, CAF, M4A) and stems export")
    func testMultiFormatExport() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("ExportTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let demoProjectURL = try SyntheticAudio.generateDemoDirectory(at: tmp)
        let project = try DocumentStore.decode(Data(contentsOf: demoProjectURL))
        let cache = WaveformCache()

        for fmt in [ExportFormat.wav, .aiff, .caf, .m4a] {
            let outURL = tmp.appendingPathComponent("mix.\(fmt.fileExtension)")
            let res = try AudioExporter.export(
                project: project,
                waveforms: cache,
                to: outURL,
                options: ExportOptions(
                    format: fmt,
                    sampleRate: 48_000,
                    bitDepth: .int24,
                    channels: 2,
                    range: 0.2...2.2,
                    normalizePeak: true,
                    targetPeakDB: -0.1
                ),
                baseURL: demoProjectURL
            )
            #expect(fm.fileExists(atPath: res.url.path))
            #expect(abs(res.duration - 2.0) < 0.15)
        }

        let stemsDir = tmp.appendingPathComponent("stems", isDirectory: true)
        let stemURLs = try AudioExporter.exportStems(
            project: project,
            waveforms: cache,
            directory: stemsDir,
            format: .wav,
            baseURL: demoProjectURL
        )
        #expect(stemURLs.count == 3)
    }

    @Test("RenderPlan honors clip-level pan during playback and export")
    func testClipPanRendering() throws {
        let sampleRate = 48_000.0
        let frames = 2048
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-pan-test-\(UUID().uuidString).wav")
        let constant = [Float](repeating: 0.5, count: frames)
        let pcm = AudioPCMData(url: url, sampleRate: sampleRate, channels: [constant, constant], formatSummary: "TEST")
        let store = PCMStore()
        store.set(pcm, for: url)

        var project = AudioProject(sampleRate: sampleRate)
        let clip = AudioClip(
            name: "PanLeft",
            path: url.path,
            offset: 0,
            sourceStart: 0,
            duration: Double(frames) / sampleRate,
            sourceDuration: Double(frames) / sampleRate,
            gainDB: 0,
            pan: -1.0
        )
        project.addClip(clip, toTrack: project.tracks[0].id)

        let plan = RenderPlan(project: project, projectURL: nil, pcmStore: store, preloadMissing: false)
        var outL = [Float](repeating: 0, count: 512)
        var outR = [Float](repeating: 0, count: 512)
        let (peakL, peakR) = outL.withUnsafeMutableBufferPointer { pL in
            outR.withUnsafeMutableBufferPointer { pR in
                plan.render(startTime: 0, frameCount: 512, sampleRate: sampleRate, outLeft: pL.baseAddress!, outRight: pR.baseAddress!)
            }
        }
        #expect(peakL > 0.45)
        #expect(peakR < 0.01)
    }

    @Test("AudioExporter respects custom targetPeakDB and playbackRate")
    func testExportCustomPeakAndPlaybackRate() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("ExportRateTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let wavURL = tmp.appendingPathComponent("tone.wav")
        try SyntheticAudio.writeSpeechCadenceWAV(to: wavURL, duration: 2.0)

        var project = AudioProject(sampleRate: 48_000, playbackRate: 2.0)
        let clip = AudioClip(name: "Tone", path: wavURL.path, offset: 0, sourceStart: 0, duration: 2.0, sourceDuration: 2.0)
        project.addClip(clip, toTrack: project.tracks[0].id)

        let outURL = tmp.appendingPathComponent("out.wav")
        let res = try AudioExporter.export(
            project: project,
            waveforms: nil,
            to: outURL,
            options: ExportOptions(format: .wav, sampleRate: 48_000, bitDepth: .int24, normalizePeak: true, targetPeakDB: -3.0),
            baseURL: nil
        )
        // At 2.0x playbackRate, a 2.0s project renders to 1.0s of audio
        #expect(abs(res.duration - 1.0) < 0.05)
        // Custom targetPeakDB (-3.0 dBFS) must be respected instead of hardcoded -0.1 dBFS
        #expect(abs(res.peakDB - (-3.0)) < 0.25)
    }

    @Test("AudioPCMData and Waveform guard non-finite and extreme timestamps without trapping")
    func testPCMAndWaveformExtremeTimestamps() {
        let pcm = AudioPCMData(
            url: URL(fileURLWithPath: "/tmp/synthetic.wav"),
            sampleRate: 48_000,
            channels: [[0.1, 0.2, 0.3, 0.4]],
            formatSummary: "WAV 48 kHz"
        )
        #expect(pcm.sample(at: .nan) == (0, 0))
        #expect(pcm.sample(at: .infinity) == (0, 0))
        #expect(pcm.sample(at: -.infinity) == (0, 0))
        #expect(pcm.sample(at: 1e20) == (0, 0))

        let wave = Waveform(binsPerSecond: 400, peaks: [0.2, 0.5, 0.8])
        #expect(wave.values(at: .nan, window: 0.1).peak == 0)
        #expect(wave.values(at: .infinity, window: 0.1).peak == 0)
        #expect(wave.values(at: 1e20, window: 1e20).peak == 0)
        #expect(wave.values(at: 0.0, window: .infinity).peak == 0.8)
    }
}
