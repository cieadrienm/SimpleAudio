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

    @Test("AudioAnalysis clamps trailing silence to fileDuration and guards non-finite zero-crossing")
    func testSilenceClampingAndZeroCrossingSafety() {
        // 100 bins at 400 bins/s = 0.25s, but fileDuration is 0.22s (partial last bin)
        let wave = Waveform(binsPerSecond: 400, peaks: [Float](repeating: 0.0, count: 100), fileDuration: 0.22)
        let silences = AudioAnalysis.detectSilences(in: wave, thresholdDB: -42, minDuration: 0.1)
        #expect(silences.count == 1)
        #expect(silences[0].end <= 0.22 + 1e-9)

        let pcm = AudioPCMData(
            url: URL(fileURLWithPath: "/tmp/zc.wav"),
            sampleRate: 48_000,
            channels: [[-0.5, 0.5, -0.5, 0.5]],
            formatSummary: "TEST"
        )
        #expect(AudioAnalysis.nearestZeroCrossing(in: pcm, around: .nan, window: 0.01) == 0)
        #expect(AudioAnalysis.nearestZeroCrossing(in: pcm, around: .infinity, window: 0.01) == 0)
        #expect(AudioAnalysis.nearestZeroCrossing(in: pcm, around: 0.0001, window: .nan).isFinite)
    }

    @Test("ITU-R BS.1770-4 K-weighting LUFS is consistent across 44.1 kHz, 48 kHz, and 96 kHz")
    func testLUFSConsistentAcrossSampleRates() {
        func sineLUFS(freq: Double, sampleRate: Double) -> Double {
            let count = Int(sampleRate * 1.2)
            let amp: Float = 0.25
            var buf = [Float](repeating: 0, count: count)
            for i in 0..<count {
                buf[i] = amp * Float(sin(2.0 * Double.pi * freq * Double(i) / sampleRate))
            }
            return AudioAnalysis.measureIntegratedLUFS(left: buf, right: buf, sampleRate: sampleRate)
        }
        // 2.5 kHz sits right in the BS.1770-4 high-shelf transition (+4 dB above ~1.5 kHz).
        // Using 48 kHz coefficients blindly at 96 kHz shifts the shelf to 3 kHz and skews LUFS by > 1.5 LU.
        let lufs44 = sineLUFS(freq: 2500, sampleRate: 44_100)
        let lufs48 = sineLUFS(freq: 2500, sampleRate: 48_000)
        let lufs96 = sineLUFS(freq: 2500, sampleRate: 96_000)
        #expect(abs(lufs44 - lufs48) < 0.35)
        #expect(abs(lufs96 - lufs48) < 0.35)
    }

    @Test("RenderPlan.renderLoopAware wraps sample-accurately without leaking audio past loop end")
    func testRenderPlanLoopBoundarySampleAccurate() {
        let sampleRate = 48_000.0
        let frames = 14_400 // 0.3s
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loop-wrap-\(UUID().uuidString).wav")
        // [0.0 ..< 0.1s] = +0.5, [0.1s ..< 0.3s] = -0.5 (outside loop!)
        var samples = [Float](repeating: -0.5, count: frames)
        let loopFrames = Int(0.1 * sampleRate) // 4800
        for i in 0..<loopFrames { samples[i] = 0.5 }
        let pcm = AudioPCMData(url: url, sampleRate: sampleRate, channels: [samples, samples], formatSummary: "TEST")
        let store = PCMStore()
        store.set(pcm, for: url)

        var project = AudioProject(sampleRate: sampleRate, loopRange: 0.0...0.1)
        let clip = AudioClip(name: "LoopTest", path: url.path, offset: 0, sourceStart: 0, duration: 0.3, sourceDuration: 0.3)
        project.addClip(clip, toTrack: project.tracks[0].id)

        let plan = RenderPlan(project: project, projectURL: nil, pcmStore: store, preloadMissing: false)
        var outL = [Float](repeating: 0, count: 512)
        var outR = [Float](repeating: 0, count: 512)
        // Start 200 samples before loop end (0.1s); remaining 312 samples must wrap to 0.0s (+0.5), NEVER leak -0.5!
        let startTime = Double(loopFrames - 200) / sampleRate
        let result = outL.withUnsafeMutableBufferPointer { pL in
            outR.withUnsafeMutableBufferPointer { pR in
                plan.renderLoopAware(
                    startTime: startTime,
                    frameCount: 512,
                    sampleRate: sampleRate,
                    loopRange: 0.0...0.1,
                    outLeft: pL.baseAddress!,
                    outRight: pR.baseAddress!
                )
            }
        }
        #expect(result.didWrap)
        #expect(outL.allSatisfy { $0 > 0.0 })
        #expect(abs(result.nextTime - (Double(312) / sampleRate)) < 1e-4)
    }

    @Test("AudioExporter honors bitDepth for CAF and exports FLAC natively")
    func testCAFBitDepthAndFLACExport() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("ExportFmtTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let wavURL = tmp.appendingPathComponent("src.wav")
        try SyntheticAudio.writeSpeechCadenceWAV(to: wavURL, duration: 0.5)
        var project = AudioProject(sampleRate: 48_000)
        project.addClip(AudioClip(name: "Src", path: wavURL.path, offset: 0, sourceStart: 0, duration: 0.5, sourceDuration: 0.5), toTrack: project.tracks[0].id)

        let caf16 = tmp.appendingPathComponent("out16.caf")
        let caf32 = tmp.appendingPathComponent("out32.caf")
        _ = try AudioExporter.export(project: project, to: caf16, options: ExportOptions(format: .caf, sampleRate: 48_000, bitDepth: .int16))
        _ = try AudioExporter.export(project: project, to: caf32, options: ExportOptions(format: .caf, sampleRate: 48_000, bitDepth: .float32))
        let size16 = (try fm.attributesOfItem(atPath: caf16.path)[.size] as? NSNumber)?.intValue ?? 0
        let size32 = (try fm.attributesOfItem(atPath: caf32.path)[.size] as? NSNumber)?.intValue ?? 0
        // 16-bit CAF must be significantly smaller (~half) than 32-bit float CAF
        #expect(size16 > 0 && size32 > 0)
        #expect(size16 < Int(Double(size32) * 0.65))

        let flacURL = tmp.appendingPathComponent("out.flac")
        _ = try AudioExporter.export(project: project, to: flacURL, options: ExportOptions(format: .flac, sampleRate: 48_000, bitDepth: .int24))
        #expect(fm.fileExists(atPath: flacURL.path))
    }

    @Test("PCMStore evicts LRU entries under byte budget while retaining active URLs")
    func testPCMStoreLRUBudgetEviction() {
        let store = PCMStore(maxBytes: 25_000) // ~6250 floats max
        let u1 = URL(fileURLWithPath: "/tmp/pcm-lru-1.wav")
        let u2 = URL(fileURLWithPath: "/tmp/pcm-lru-2.wav")
        let u3 = URL(fileURLWithPath: "/tmp/pcm-lru-3.wav")
        let samples = [Float](repeating: 0.1, count: 3_000) // 12_000 bytes mono
        store.set(AudioPCMData(url: u1, sampleRate: 48_000, channels: [samples], formatSummary: "T"), for: u1)
        store.set(AudioPCMData(url: u2, sampleRate: 48_000, channels: [samples], formatSummary: "T"), for: u2)
        // Touch u1 so u2 becomes LRU
        #expect(store.get(u1) != nil)
        store.set(AudioPCMData(url: u3, sampleRate: 48_000, channels: [samples], formatSummary: "T"), for: u3)
        // Budget is 25_000 bytes (fits 2 x 12_000 = 24_000), so u2 must be evicted while u1 and u3 remain
        #expect(store.get(u2) == nil)
        #expect(store.get(u1) != nil)
        #expect(store.get(u3) != nil)
    }
}
