import Accelerate
import AudioToolbox
import AVFoundation
import Foundation
import SimpleAudioCore

public typealias ExportFormat = AudioExportFormat

public enum ExportBitDepth: Int, CaseIterable, Codable, Sendable, Identifiable {
    case int16 = 16
    case int24 = 24
    case float32 = 32

    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .int16: return L("16 bits", "16-bit")
        case .int24: return L("24 bits", "24-bit")
        case .float32: return "32f"
        }
    }
}

public struct ExportOptions: Equatable, Sendable {
    public var format: ExportFormat
    public var sampleRate: Double
    public var bitDepth: ExportBitDepth
    public var bitRateKbps: Int
    public var channels: Int
    public var range: ClosedRange<Double>?
    public var normalizePeak: Bool
    public var targetPeakDB: Double
    public var normalizeLUFS: Bool
    public var targetLUFS: Double

    public init(
        format: ExportFormat = .wav,
        sampleRate: Double = 48_000,
        bitDepth: ExportBitDepth = .int24,
        bitRateKbps: Int = 256,
        channels: Int = 2,
        range: ClosedRange<Double>? = nil,
        normalizePeak: Bool = false,
        targetPeakDB: Double = -0.1,
        normalizeLUFS: Bool = false,
        targetLUFS: Double = -14.0
    ) {
        self.format = format
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitRateKbps = bitRateKbps
        self.channels = channels
        self.range = range
        self.normalizePeak = normalizePeak
        self.targetPeakDB = targetPeakDB
        self.normalizeLUFS = normalizeLUFS
        self.targetLUFS = targetLUFS
    }

    public var audioExportOptions: AudioExportOptions {
        let norm: AudioNormalization = normalizeLUFS ? .lufs : (normalizePeak ? .peak : .none)
        return AudioExportOptions(
            format: format,
            sampleRate: sampleRate,
            bitDepth: bitDepth.rawValue,
            bitRateKbps: bitRateKbps,
            channels: channels,
            normalization: norm,
            targetPeakDB: targetPeakDB,
            targetLUFS: targetLUFS,
            range: range
        )
    }
}

public struct ExportResult: Equatable, Sendable {
    public var url: URL
    public var format: ExportFormat
    public var duration: Double
    public var sampleRate: Double
    public var channels: Int
    public var peakDB: Double
    public var integratedLUFS: Double
    public var appliedGainDB: Double
}

public enum AudioExportFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case wav
    case aiff
    case caf
    case m4a
    case alac
    case flac
    case mp3
    case mid

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .wav: return "WAV (PCM)"
        case .aiff: return "AIFF (PCM)"
        case .caf: return "CAF (Core Audio)"
        case .m4a: return "M4A (AAC)"
        case .alac: return "M4A (Apple Lossless)"
        case .flac: return "FLAC"
        case .mp3: return "MP3"
        case .mid: return L("MIDI Standard (.mid)", "Standard MIDI (.mid)")
        }
    }

    public var fileExtension: String {
        switch self {
        case .wav: return "wav"
        case .aiff: return "aiff"
        case .caf: return "caf"
        case .m4a, .alac: return "m4a"
        case .flac: return "flac"
        case .mp3: return "mp3"
        case .mid: return "mid"
        }
    }

    public var supportsBitDepth: Bool {
        switch self {
        case .wav, .aiff, .caf, .alac, .flac: return true
        case .m4a, .mp3, .mid: return false
        }
    }
}

public enum AudioNormalization: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case peak
    case lufs

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return L("Aucune", "None")
        case .peak: return L("Crête (−0.1 dBFS)", "Peak (−0.1 dBFS)")
        case .lufs: return "Loudness (−14 LUFS)"
        }
    }
}

public struct AudioExportOptions: Equatable, Sendable {
    public var format: AudioExportFormat
    public var sampleRate: Double
    public var bitDepth: Int
    public var bitRateKbps: Int
    public var channels: Int
    public var normalization: AudioNormalization
    public var targetPeakDB: Double
    public var targetLUFS: Double
    public var range: ClosedRange<Double>?

    public init(
        format: AudioExportFormat = .wav,
        sampleRate: Double = 48_000,
        bitDepth: Int = 24,
        bitRateKbps: Int = 256,
        channels: Int = 2,
        normalization: AudioNormalization = .none,
        targetPeakDB: Double = -0.1,
        targetLUFS: Double = -14.0,
        range: ClosedRange<Double>? = nil
    ) {
        self.format = format
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitRateKbps = bitRateKbps
        self.channels = min(max(channels, 1), 2)
        self.normalization = normalization
        self.targetPeakDB = targetPeakDB
        self.targetLUFS = targetLUFS
        self.range = range
    }
}

public enum AudioExportError: Error, LocalizedError, Equatable {
    case emptyProject
    case invalidRange
    case cannotCreateFile(String)
    case encodingFailed(String)
    case ffmpegRequiredForMP3

    public var errorDescription: String? {
        switch self {
        case .emptyProject: return L("Projet vide (aucun clip à exporter)", "Empty project (no clips to export)")
        case .invalidRange: return L("Plage d'export invalide", "Invalid export range")
        case .cannotCreateFile(let m): return L("Impossible de créer le fichier : \(m)", "Cannot create file: \(m)")
        case .encodingFailed(let m): return L("Échec de l'encodage : \(m)", "Encoding failed: \(m)")
        case .ffmpegRequiredForMP3: return L("ffmpeg est requis pour l'export MP3", "ffmpeg is required for MP3 export")
        }
    }
}

public enum AudioExporter {
    /// Renders `project` into memory as `(left: [Float], right: [Float])` at `options.sampleRate` and applies normalization.
    public static func renderMixdown(
        project: AudioProject,
        projectURL: URL?,
        options: AudioExportOptions = AudioExportOptions(),
        pcmStore: PCMStore = .shared,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> (left: [Float], right: [Float], peakDB: Double, lufs: Double) {
        let plan = RenderPlan(project: project, projectURL: projectURL, pcmStore: pcmStore, preloadMissing: true)
        let start = options.range?.lowerBound ?? 0
        let end = options.range?.upperBound ?? plan.totalDuration
        let duration = end - start
        guard duration > 0.001, plan.hasRenderableContent else {
            throw AudioExportError.emptyProject
        }

        let sampleRate = max(8_000, options.sampleRate)
        let renderedDuration = duration / max(0.25, plan.playbackRate)
        let totalFrames = max(1, Int((renderedDuration * sampleRate).rounded()))
        var left = [Float](repeating: 0, count: totalFrames)
        var right = [Float](repeating: 0, count: totalFrames)

        let chunkFrames = 65_536
        var rendered = 0
        try left.withUnsafeMutableBufferPointer { pL in
            try right.withUnsafeMutableBufferPointer { pR in
                while rendered < totalFrames {
                    if Task.isCancelled { throw CancellationError() }
                    let take = min(chunkFrames, totalFrames - rendered)
                    let chunkStart = start + (Double(rendered) / sampleRate) * plan.playbackRate
                    _ = plan.render(
                        startTime: chunkStart,
                        frameCount: take,
                        sampleRate: sampleRate,
                        outLeft: pL.baseAddress! + rendered,
                        outRight: pR.baseAddress! + rendered
                    )
                    rendered += take
                    progress?(0.7 * Double(rendered) / Double(totalFrames))
                }
            }
        }

        // Downmix to mono if requested (in-place without Swift CoW overlap)
        if options.channels == 1 {
            var half: Float = 0.5
            left.withUnsafeMutableBufferPointer { pL in
                right.withUnsafeBufferPointer { pR in
                    vDSP_vasm(pL.baseAddress!, 1, pR.baseAddress!, 1, &half, pL.baseAddress!, 1, vDSP_Length(totalFrames))
                }
            }
            right = left
        }

        // Normalization
        switch options.normalization {
        case .none:
            break
        case .peak:
            var maxL: Float = 0, maxR: Float = 0
            vDSP_maxmgv(left, 1, &maxL, vDSP_Length(totalFrames))
            vDSP_maxmgv(right, 1, &maxR, vDSP_Length(totalFrames))
            let peak = max(maxL, maxR)
            if peak > 1e-6 {
                let target = Float(pow(10.0, options.targetPeakDB / 20.0))
                var scale = target / peak
                left.withUnsafeMutableBufferPointer { p in
                    vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(totalFrames))
                }
                right.withUnsafeMutableBufferPointer { p in
                    vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(totalFrames))
                }
            }
        case .lufs:
            let measuredLUFS = AudioAnalysis.measureIntegratedLUFS(left: left, right: right, sampleRate: sampleRate)
            if measuredLUFS > -65 {
                let deltaDB = options.targetLUFS - measuredLUFS
                var scale = Float(pow(10.0, deltaDB / 20.0))
                // Cap scale so true peak does not exceed -1.0 dBFS
                var maxL: Float = 0, maxR: Float = 0
                vDSP_maxmgv(left, 1, &maxL, vDSP_Length(totalFrames))
                vDSP_maxmgv(right, 1, &maxR, vDSP_Length(totalFrames))
                let peak = max(maxL, maxR)
                let ceiling = Float(pow(10.0, -1.0 / 20.0))
                if peak * scale > ceiling, peak > 1e-6 {
                    scale = ceiling / peak
                }
                left.withUnsafeMutableBufferPointer { p in
                    vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(totalFrames))
                }
                right.withUnsafeMutableBufferPointer { p in
                    vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(totalFrames))
                }
            }
        }

        // Soft clip protection at ±1.0
        var lo: Float = -1.0, hi: Float = 1.0
        left.withUnsafeMutableBufferPointer { p in
            vDSP_vclip(p.baseAddress!, 1, &lo, &hi, p.baseAddress!, 1, vDSP_Length(totalFrames))
        }
        right.withUnsafeMutableBufferPointer { p in
            vDSP_vclip(p.baseAddress!, 1, &lo, &hi, p.baseAddress!, 1, vDSP_Length(totalFrames))
        }

        var finalPeakL: Float = 0, finalPeakR: Float = 0
        vDSP_maxmgv(left, 1, &finalPeakL, vDSP_Length(totalFrames))
        vDSP_maxmgv(right, 1, &finalPeakR, vDSP_Length(totalFrames))
        let maxPeak = max(finalPeakL, finalPeakR)
        let peakDB = maxPeak > 1e-6 ? 20.0 * log10(Double(maxPeak)) : -120.0
        let finalLUFS = AudioAnalysis.measureIntegratedLUFS(left: left, right: right, sampleRate: sampleRate)

        progress?(0.85)
        return (left, right, peakDB, finalLUFS)
    }

    /// Exports `project` to `destination` in the requested format.
    @discardableResult
    public static func export(
        project: AudioProject,
        waveforms: WaveformCache? = nil,
        to destination: URL,
        options: ExportOptions = ExportOptions(),
        baseURL: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> ExportResult {
        if options.format == .mid {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = MIDIFileCodec.encode(project, range: options.range)
            try data.write(to: destination, options: .atomic)
            progress?(1.0)
            let dur = options.range.map { max(0, $0.upperBound - $0.lowerBound) } ?? project.totalDuration
            return ExportResult(
                url: destination,
                format: .mid,
                duration: dur,
                sampleRate: options.sampleRate,
                channels: options.channels,
                peakDB: 0,
                integratedLUFS: -24,
                appliedGainDB: 0
            )
        }
        let ao = options.audioExportOptions
        let mix = try renderMixdown(project: project, projectURL: baseURL, options: ao, pcmStore: .shared, progress: progress)
        try writeAudioFile(left: mix.left, right: mix.right, to: destination, options: ao)
        progress?(1.0)
        let dur = Double(mix.left.count) / max(1, options.sampleRate)
        return ExportResult(
            url: destination,
            format: options.format,
            duration: dur,
            sampleRate: options.sampleRate,
            channels: options.channels,
            peakDB: mix.peakDB,
            integratedLUFS: mix.lufs,
            appliedGainDB: 0
        )
    }

    @discardableResult
    public static func exportStems(
        project: AudioProject,
        waveforms: WaveformCache? = nil,
        directory: URL,
        format: ExportFormat = .wav,
        sampleRate: Double = 48_000,
        bitDepth: ExportBitDepth = .int24,
        channels: Int = 2,
        normalization: AudioNormalization = .none,
        range: ClosedRange<Double>? = nil,
        baseURL: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> [URL] {
        let baseName = baseURL?.deletingPathExtension().lastPathComponent ?? "Stem"
        let opts = AudioExportOptions(
            format: format,
            sampleRate: sampleRate,
            bitDepth: bitDepth.rawValue,
            channels: channels,
            normalization: normalization,
            range: range
        )
        return try exportStems(project: project, projectURL: baseURL, into: directory, baseName: baseName, options: opts, progress: progress)
    }

    @discardableResult
    public static func export(
        project: AudioProject,
        projectURL: URL?,
        to destination: URL,
        options: AudioExportOptions = AudioExportOptions(),
        pcmStore: PCMStore = .shared,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> (url: URL, peakDB: Double, lufs: Double) {
        if options.format == .mid {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = MIDIFileCodec.encode(project, range: options.range)
            try data.write(to: destination, options: .atomic)
            progress?(1.0)
            return (destination, 0, -24)
        }
        let mix = try renderMixdown(project: project, projectURL: projectURL, options: options, pcmStore: pcmStore, progress: progress)
        try writeAudioFile(
            left: mix.left,
            right: mix.right,
            to: destination,
            options: options
        )
        progress?(1.0)
        return (destination, mix.peakDB, mix.lufs)
    }

    /// Exports each audible track to its own stem file `<directory>/<project>-<track>.<ext>`.
    public static func exportStems(
        project: AudioProject,
        projectURL: URL?,
        into directory: URL,
        baseName: String,
        options: AudioExportOptions = AudioExportOptions(),
        pcmStore: PCMStore = .shared,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let eligible = project.tracks.enumerated().filter { !$0.element.mute && (!$0.element.clips.isEmpty || !$0.element.notes.isEmpty) }
        var written: [URL] = []
        for (stemIdx, entry) in eligible.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let i = entry.offset
            let track = entry.element
            var single = project
            var soloTrack = track
            soloTrack.solo = false
            single.tracks = [soloTrack]
            let safeTrackName = track.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let fileName = "\(baseName)-\(String(format: "%02d", i + 1))-\(safeTrackName).\(options.format.fileExtension)"
            let outURL = directory.appendingPathComponent(fileName)
            let totalStems = Double(max(1, eligible.count))
            _ = try export(project: single, projectURL: projectURL, to: outURL, options: options, pcmStore: pcmStore) { p in
                progress?((Double(stemIdx) + p) / totalStems)
            }
            written.append(outURL)
        }
        progress?(1.0)
        return written
    }

    /// Renders a single MIDI track into a 24-bit stereo WAV file and returns the corresponding `AudioClip`.
    public static func bounceMIDITrack(
        _ track: AudioTrack,
        in project: AudioProject,
        to destinationWAV: URL,
        sampleRate: Double = 48_000
    ) throws -> AudioClip {
        guard !track.notes.isEmpty else {
            throw AudioExportError.emptyProject
        }
        var single = project
        var cleanTrack = track
        cleanTrack.mute = false
        cleanTrack.solo = false
        cleanTrack.gainDB = 0
        cleanTrack.pan = 0
        single.masterGainDB = 0
        single.tracks = [cleanTrack]

        let minStart = max(0, (track.notes.map(\.start).min() ?? 0))
        let maxEnd = max(minStart + 0.1, (track.notes.map(\.end).max() ?? 1.0) + 0.35)
        let opts = AudioExportOptions(
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: 24,
            channels: 2,
            normalization: .peak,
            range: minStart...maxEnd
        )
        _ = try export(project: single, projectURL: nil, to: destinationWAV, options: opts)
        let clipDuration = maxEnd - minStart
        return AudioClip(
            name: "\(track.name) (Audio)",
            path: destinationWAV.path,
            offset: minStart,
            sourceStart: 0,
            duration: clipDuration,
            sourceDuration: clipDuration,
            gainDB: 0,
            fadeIn: 0.01,
            fadeOut: 0.04,
            fadeShape: .cosine
        )
    }

    /// Writes planar `(left, right)` float samples to `destination` using Core Audio (`AVAudioFile` / `ffmpeg` for MP3).
    public static func writeAudioFile(
        left: [Float],
        right: [Float],
        to destination: URL,
        options: AudioExportOptions
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)

        if options.format == .mp3 {
            try writeMP3WithFFmpeg(left: left, right: right, to: destination, options: options)
            return
        }

        let totalFrames = left.count
        let ch = AVAudioChannelCount(options.channels)
        let chunkFrames = min(65_536, max(1, totalFrames))
        guard let processingFormat = AVAudioFormat(standardFormatWithSampleRate: options.sampleRate, channels: ch),
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(chunkFrames)),
              let floatData = pcmBuffer.floatChannelData else {
            throw AudioExportError.cannotCreateFile(destination.lastPathComponent)
        }

        let settings = fileSettings(for: options)

        do {
            // `processingFormat` is always non-interleaved Float32; match `interleaved: false` across all CoreAudio formats including FLAC.
            let outFile = try AVAudioFile(
                forWriting: destination,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            var offset = 0
            try left.withUnsafeBufferPointer { srcL in
                try right.withUnsafeBufferPointer { srcR in
                    while offset < totalFrames {
                        if Task.isCancelled { throw CancellationError() }
                        let count = min(chunkFrames, totalFrames - offset)
                        pcmBuffer.frameLength = AVAudioFrameCount(count)
                        floatData[0].update(from: srcL.baseAddress! + offset, count: count)
                        if options.channels >= 2 {
                            floatData[1].update(from: srcR.baseAddress! + offset, count: count)
                        }
                        try outFile.write(from: pcmBuffer)
                        offset += count
                    }
                }
            }
        } catch let cancel as CancellationError {
            try? fm.removeItem(at: destination)
            throw cancel
        } catch {
            // Fallback to ffmpeg if system encoder refuses specific bit-depth/container combo
            if let ffmpeg = findFFmpeg() {
                try writeViaFFmpeg(ffmpeg: ffmpeg, left: left, right: right, to: destination, options: options)
            } else {
                throw AudioExportError.encodingFailed(error.localizedDescription)
            }
        }
    }

    private static func fileSettings(for options: AudioExportOptions) -> [String: Any] {
        let sr = options.sampleRate
        let ch = options.channels
        let depth = options.bitDepth
        let isFloat = depth == 32

        switch options.format {
        case .wav:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVLinearPCMBitDepthKey: depth,
                AVLinearPCMIsFloatKey: isFloat,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        case .aiff:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVLinearPCMBitDepthKey: depth,
                AVLinearPCMIsFloatKey: isFloat,
                AVLinearPCMIsBigEndianKey: !isFloat,
                AVLinearPCMIsNonInterleaved: false,
            ]
        case .caf:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVLinearPCMBitDepthKey: depth,
                AVLinearPCMIsFloatKey: isFloat,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        case .m4a:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVEncoderBitRateKey: options.bitRateKbps * 1000,
            ]
        case .alac:
            return [
                AVFormatIDKey: kAudioFormatAppleLossless,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVEncoderBitDepthHintKey: depth == 32 ? 24 : depth,
            ]
        case .flac:
            return [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVLinearPCMBitDepthKey: depth == 32 ? 24 : depth,
            ]
        case .mp3, .mid:
            return [:]
        }
    }

    public static func findFFmpeg() -> URL? {
        let candidates = [
            "/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg",
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/ffmpeg" }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private static func writeMP3WithFFmpeg(
        left: [Float],
        right: [Float],
        to destination: URL,
        options: AudioExportOptions
    ) throws {
        guard let ffmpeg = findFFmpeg() else {
            throw AudioExportError.ffmpegRequiredForMP3
        }
        try writeViaFFmpeg(ffmpeg: ffmpeg, left: left, right: right, to: destination, options: options)
    }

    private static func writeViaFFmpeg(
        ffmpeg: URL,
        left: [Float],
        right: [Float],
        to destination: URL,
        options: AudioExportOptions
    ) throws {
        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("SimpleAudio-export-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempWAV) }

        var wavOptions = options
        wavOptions.format = .wav
        wavOptions.bitDepth = 32
        try writeAudioFile(left: left, right: right, to: tempWAV, options: wavOptions)

        var args = ["-y", "-loglevel", "error", "-i", tempWAV.path]
        switch options.format {
        case .mp3:
            args += ["-c:a", "libmp3lame", "-b:a", "\(options.bitRateKbps)k"]
        case .flac:
            args += ["-c:a", "flac"]
        case .m4a:
            args += ["-c:a", "aac", "-b:a", "\(options.bitRateKbps)k"]
        case .alac:
            args += ["-c:a", "alac"]
        default:
            break
        }
        args.append(destination.path)

        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        // Drain stderr concurrently to prevent 64 KB pipe buffer deadlocks
        final class ErrCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func append(_ chunk: Data) {
                lock.lock()
                if data.count < 65_536 {
                    data.append(chunk.prefix(65_536 - data.count))
                }
                lock.unlock()
            }
            func string() -> String {
                lock.lock()
                defer { lock.unlock() }
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let collector = ErrCollector()
        let readGroup = DispatchGroup()
        readGroup.enter()
        let readHandle = errPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty { break }
                collector.append(chunk)
            }
            readGroup.leave()
        }

        try process.run()
        let deadline = Date().addingTimeInterval(180)
        while process.isRunning {
            if Task.isCancelled {
                process.terminate()
                process.waitUntilExit()
                readGroup.wait()
                try? FileManager.default.removeItem(at: destination)
                throw CancellationError()
            }
            if Date() > deadline {
                process.terminate()
                process.waitUntilExit()
                readGroup.wait()
                try? FileManager.default.removeItem(at: destination)
                throw AudioExportError.encodingFailed("ffmpeg timed out")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        readGroup.wait()
        guard process.terminationStatus == 0 else {
            let msg = collector.string()
            throw AudioExportError.encodingFailed(msg.isEmpty ? "ffmpeg code \(process.terminationStatus)" : msg)
        }
    }
}
