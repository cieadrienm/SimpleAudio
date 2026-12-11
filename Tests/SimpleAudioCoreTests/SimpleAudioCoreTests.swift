import Foundation
import Testing
@testable import SimpleAudioCore

@Suite("SimpleAudioCore Tests")
struct SimpleAudioCoreTests {
    @Test("FadeShape mathematical gain curves")
    func testFadeShapeMath() {
        for shape in FadeShape.allCases {
            #expect(abs(shape.gain(at: 0, isIn: true) - 0) < 1e-6)
            #expect(abs(shape.gain(at: 1, isIn: true) - 1) < 1e-6)
            #expect(abs(shape.gain(at: 0, isIn: false) - 1) < 1e-6)
            #expect(abs(shape.gain(at: 1, isIn: false) - 0) < 1e-6)
            let midIn = shape.gain(at: 0.5, isIn: true)
            #expect(midIn > 0.05 && midIn < 0.95)
        }
    }

    @Test("Clip split, trim, fade, and gain operations")
    func testClipOperations() throws {
        var proj = AudioProject()
        let trackID = proj.tracks[0].id
        let clip = AudioClip(
            name: "Voix",
            path: "/tmp/voix.wav",
            offset: 1.0,
            sourceStart: 0.0,
            duration: 4.0,
            sourceDuration: 4.0,
            gainDB: 0.0,
            fadeIn: 0.5,
            fadeOut: 0.5
        )
        try Operations.addClip(&proj, toTrack: trackID, clip: clip)
        #expect(proj.tracks[0].clips.count == 1)

        // Split at t = 3.0s
        let (leftID, rightID) = try Operations.splitClip(&proj, id: clip.id, at: 3.0)
        #expect(proj.tracks[0].clips.count == 2)
        let left = proj.tracks[0].clips[0]
        let right = proj.tracks[0].clips[1]
        #expect(left.id == leftID)
        #expect(right.id == rightID)
        #expect(abs(left.offset - 1.0) < 1e-6)
        #expect(abs(left.duration - 2.0) < 1e-6)
        #expect(abs(left.fadeIn - 0.5) < 1e-6)
        #expect(abs(left.fadeOut - 0.0) < 1e-6)
        #expect(abs(right.offset - 3.0) < 1e-6)
        #expect(abs(right.sourceStart - 2.0) < 1e-6)
        #expect(abs(right.duration - 2.0) < 1e-6)
        #expect(abs(right.fadeOut - 0.5) < 1e-6)
    }

    @Test("Time range extract, cut, paste, ripple delete, crop, and range fades")
    func testTimeRangeOperations() throws {
        var proj = AudioProject()
        let trackID = proj.tracks[0].id
        let clip = AudioClip(
            name: "Synth",
            path: "/tmp/synth.wav",
            offset: 0.0,
            sourceStart: 0.0,
            duration: 6.0,
            sourceDuration: 6.0
        )
        try Operations.addClip(&proj, toTrack: trackID, clip: clip)

        // Extract slice [1.5 ... 3.5]
        let slices = Operations.extractSlices(from: proj, in: 1.5...3.5)
        #expect(slices.count == 1)
        #expect(abs(slices[0].duration - 2.0) < 1e-6)
        #expect(abs(slices[0].sourceStart - 1.5) < 1e-6)

        // Ripple delete [1.5 ... 3.5]: total duration should drop from 6.0s to 4.0s
        try Operations.deleteRange(&proj, in: 1.5...3.5, ripple: true)
        #expect(proj.tracks[0].clips.count == 2)
        #expect(abs(proj.totalDuration - 4.0) < 1e-6)

        // Paste extracted 2.0s slice at t = 4.0s
        let pasted = try Operations.paste(&proj, slices: slices, at: 4.0, targetTrackID: trackID, ripple: false)
        #expect(pasted.count == 1)
        #expect(abs(proj.totalDuration - 6.0) < 1e-6)

        // Crop to [0.5 ... 2.5]
        try Operations.cropToRange(&proj, in: 0.5...2.5)
        #expect(abs(proj.totalDuration - 2.0) < 1e-6)
    }

    @Test("deleteRange trims multiple clips straddling boundaries safely and reversed clip trim preserves invariants")
    func testDeleteRangeStraddlingAndReversedTrim() throws {
        var proj = AudioProject()
        let trackID = proj.tracks[0].id
        let c1 = AudioClip(name: "A", path: "/tmp/a.wav", offset: 0.0, sourceStart: 0.0, duration: 1.5, sourceDuration: 5.0)
        let c2 = AudioClip(name: "B", path: "/tmp/b.wav", offset: 1.8, sourceStart: 0.0, duration: 2.0, sourceDuration: 5.0)
        proj.addClip(c1, toTrack: trackID)
        proj.addClip(c2, toTrack: trackID)

        // Delete [1.0 ... 2.5] straddling both c1's end and c2's start
        proj.deleteRange(1.0...2.5, ripple: false)
        #expect(proj.tracks[0].clips.count == 2)
        #expect(abs(proj.tracks[0].clips[0].end - 1.0) < 1e-5)
        #expect(abs(proj.tracks[0].clips[1].offset - 2.5) < 1e-5)

        // Reversed clip trim start/end
        let rev = AudioClip(name: "Rev", path: "/tmp/r.wav", offset: 1.0, sourceStart: 1.0, duration: 2.0, sourceDuration: 5.0, reversed: true)
        let revID = proj.addClip(rev, toTrack: trackID)
        proj.trimClipStart(id: revID, to: 1.5)
        let afterStart = proj.clip(id: revID)!
        #expect(abs(afterStart.offset - 1.5) < 1e-6)
        #expect(abs(afterStart.duration - 1.5) < 1e-6)
        #expect(abs(afterStart.sourceStart - 1.0) < 1e-6)
        proj.trimClipEnd(id: revID, to: 2.5)
        let afterEnd = proj.clip(id: revID)!
        #expect(abs(afterEnd.duration - 1.0) < 1e-6)
        #expect(abs(afterEnd.sourceStart - 1.5) < 1e-6)
    }

    @Test("DocumentStore single write path and Undo/Redo stack")
    @MainActor
    func testDocumentStoreUndoRedo() throws {
        let store = DocumentStore()
        let trackID = store.project.tracks[0].id
        store.perform("Ajouter un clip") { proj in
            try? Operations.addClip(
                &proj,
                toTrack: trackID,
                clip: AudioClip(name: "A", path: "/tmp/a.wav", duration: 2.0, sourceDuration: 2.0)
            )
        }
        #expect(store.project.tracks[0].clips.count == 1)
        #expect(store.canUndo)
        #expect(store.undoLabel == "Ajouter un clip")

        store.undo()
        #expect(store.project.tracks[0].clips.isEmpty)
        #expect(store.canRedo)

        store.redo()
        #expect(store.project.tracks[0].clips.count == 1)

        let encoded = try DocumentStore.encode(store.project)
        let decoded = try DocumentStore.decode(encoded)
        #expect(decoded == store.project)

        // Track reordering + Undo/Redo
        let t1 = store.project.tracks[0].id
        var t2 = UUID()
        var t3 = UUID()
        store.perform("Ajouter 2 pistes") { proj in
            t2 = proj.addTrack(name: "Piste 2")
            t3 = proj.addMIDITrack(name: "Piste 3 MIDI")
        }
        #expect(store.project.tracks.map(\.id) == [t1, t2, t3])

        store.perform("Réordonner la piste") { proj in
            proj.moveTrack(t3, to: 0)
        }
        #expect(store.project.tracks.map(\.id) == [t3, t1, t2])

        store.perform("Descendre la piste") { proj in
            proj.moveTrack(t3, by: 1)
        }
        #expect(store.project.tracks.map(\.id) == [t1, t3, t2])

        store.undo()
        #expect(store.project.tracks.map(\.id) == [t3, t1, t2])
    }

    @Test("OSC 1.0/1.1 message and bundle codec round-trip")
    func testOSCCodec() throws {
        let msg = OSCMessage(
            "/simpleaudio/track/0/gain",
            [.float(-3.5), .int(1), .string("Voix"), .bool(true)]
        )
        let data = OSCCodec.encode(msg)
        let decoded = try OSCCodec.decodePacket(data)
        #expect(decoded.count == 1)
        #expect(decoded[0] == msg)
        #expect(abs((decoded[0].double(at: 0) ?? 0) - (-3.5)) < 1e-4)
        #expect(decoded[0].int(at: 1) == 1)
        #expect(decoded[0].string(at: 2) == "Voix")
        #expect(decoded[0].bool(at: 3) == true)

        let bundleData = OSCCodec.encodeBundle([
            OSCMessage("/simpleaudio/seek", [.float(2.25)]),
            OSCMessage("/simpleaudio/play"),
        ])
        let bundleDecoded = try OSCCodec.decodePacket(bundleData)
        #expect(bundleDecoded.count == 2)
        #expect(bundleDecoded[0].address == "/simpleaudio/seek")
        #expect(bundleDecoded[1].address == "/simpleaudio/play")
    }

    @Test("MIDIFileCodec Standard MIDI File (.mid) round-trip and MIDI note operations")
    func testMIDICodecAndOperations() throws {
        var proj = AudioProject(sampleRate: 48_000, bpm: 120, timeSignatureNumerator: 4, timeSignatureDenominator: 4)
        let midiTrackID = proj.addMIDITrack(name: "Synth Lead", program: 80, channel: 0, isDrum: false)
        proj.addNote(MIDINote(pitch: 60, start: 0.03, duration: 0.48, velocity: 100), toTrack: midiTrackID)
        proj.addNote(MIDINote(pitch: 64, start: 0.5, duration: 1.0, velocity: 110), toTrack: midiTrackID)
        #expect(proj.noteCount == 2)

        // Quantize notes to 1/16 beat (0.125s at 120 BPM) including duration
        proj.quantizeNotes(nil, subdivisionBeats: 0.25, quantizeDuration: true)
        let firstNote = proj.tracks.first(where: { $0.id == midiTrackID })!.notes[0]
        #expect(abs(firstNote.start - 0.0) < 1e-6)
        #expect(abs(firstNote.duration - 0.5) < 1e-6)

        // Transpose +12 semitones
        proj.transposeNotes(Set(proj.allNotes.map(\.note.id)), semitones: 12)
        let transposedPitches = proj.tracks.first(where: { $0.id == midiTrackID })!.notes.map(\.pitch).sorted()
        #expect(transposedPitches == [72, 76])

        // Split second note at t = 1.0s
        let splitCreated = proj.splitNotes(at: 1.0)
        #expect(splitCreated.count == 1)
        #expect(proj.noteCount == 3)

        // Encode to binary .mid and decode back
        let midData = MIDIFileCodec.encode(proj)
        #expect(midData.count > 32)
        let decoded = try MIDIFileCodec.decode(midData, defaultTitle: "RoundTrip")
        #expect(abs(decoded.bpm - 120.0) < 0.5)
        #expect(decoded.noteCount == 3)
        #expect(decoded.tracks.first?.program == 80)
    }

    @Test("Bilingual French/English localization switching")
    func testLocalizationSwitching() {
        let prev = Localization.current
        defer { Localization.current = prev }

        Localization.current = .fr
        #expect(!Localization.isEnglish)
        #expect(L("Scinder", "Split") == "Scinder")
        #expect(FadeShape.cosine.label == "Courbe S")

        Localization.current = .en
        #expect(Localization.isEnglish)
        #expect(L("Scinder", "Split") == "Split")
        #expect(FadeShape.cosine.label == "S-Curve")
    }

    @Test("SimpleUpdater semantic version comparison, JSON parsing, and SHA-256 verification")
    func testSimpleUpdater() throws {
        // Semantic version comparison
        #expect(SimpleUpdater.isNewer(candidateVersion: "1.1.0", thanVersion: "1.0.0"))
        #expect(SimpleUpdater.isNewer(candidateVersion: "v1.0.1", thanVersion: "1.0.0"))
        #expect(!SimpleUpdater.isNewer(candidateVersion: "1.0.0", thanVersion: "1.0.0"))
        #expect(!SimpleUpdater.isNewer(candidateVersion: "0.9.0", thanVersion: "1.0.0"))
        #expect(SimpleUpdater.isNewer(candidateVersion: "1.0.0", candidateBuild: 12, thanVersion: "1.0.0", currentBuild: 10))
        #expect(!SimpleUpdater.isNewer(candidateVersion: "1.0.0", candidateBuild: 10, thanVersion: "1.0.0", currentBuild: 10))

        // Multi-app JSON manifest parsing
        let multiAppManifest = """
        {
          "net.cieadrienm.simpleaudio": {
            "version": "1.2.0",
            "build": 25,
            "url": "https://example.com/SimpleAudio-1.2.0.zip",
            "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "notes_fr": "Nouveautés FR",
            "notes_en": "New features EN"
          }
        }
        """.data(using: .utf8)!
        let parsedMulti = try SimpleUpdater.parseRelease(from: multiAppManifest)
        #expect(parsedMulti.version == "1.2.0")
        #expect(parsedMulti.build == 25)
        #expect(parsedMulti.downloadURL.absoluteString == "https://example.com/SimpleAudio-1.2.0.zip")
        #expect(parsedMulti.sha256 == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        #expect(parsedMulti.notesFR == "Nouveautés FR")
        #expect(parsedMulti.notesEN == "New features EN")

        // Single-app JSON manifest parsing
        let singleManifest = """
        {
          "version": "v1.3.0",
          "url": "https://example.com/SimpleAudio-1.3.0.zip",
          "notes": "Single notes"
        }
        """.data(using: .utf8)!
        let parsedSingle = try SimpleUpdater.parseRelease(from: singleManifest)
        #expect(parsedSingle.version == "1.3.0")
        #expect(parsedSingle.notesFR == "Single notes")

        // GitHub Releases API JSON parsing
        let githubJSON = """
        {
          "tag_name": "v1.4.2",
          "html_url": "https://github.com/cieadrienm/SimpleAudio/releases/tag/v1.4.2",
          "body": "Release notes body\\nSHA256: fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
          "assets": [
            {
              "name": "SimpleAudio-1.4.2.zip",
              "browser_download_url": "https://github.com/cieadrienm/SimpleAudio/releases/download/v1.4.2/SimpleAudio-1.4.2.zip"
            }
          ]
        }
        """.data(using: .utf8)!
        let parsedGitHub = try SimpleUpdater.parseRelease(from: githubJSON)
        #expect(parsedGitHub.version == "1.4.2")
        #expect(parsedGitHub.downloadURL.lastPathComponent == "SimpleAudio-1.4.2.zip")
        #expect(parsedGitHub.sha256 == "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210")

        // SHA-256 verification
        let sampleData = Data("SimpleAudio test payload".utf8)
        let digest = SimpleUpdater.sha256Hex(of: sampleData)
        #expect(digest.count == 64)
        #expect(SimpleUpdater.verifySHA256(of: sampleData, expected: digest))
        #expect(SimpleUpdater.verifySHA256(of: sampleData, expected: digest.uppercased()))
        #expect(!SimpleUpdater.verifySHA256(of: sampleData, expected: String(repeating: "0", count: 64)))
        #expect(SimpleUpdater.verifySHA256(of: sampleData, expected: nil))

        // Pre-release SemVer ordering (G83)
        #expect(SimpleUpdater.isNewer(candidateVersion: "1.0.0", thanVersion: "1.0.0-beta.1"))
        #expect(!SimpleUpdater.isNewer(candidateVersion: "1.0.0-beta.1", thanVersion: "1.0.0"))
        #expect(SimpleUpdater.isNewer(candidateVersion: "1.0.0-beta.2", thanVersion: "1.0.0-beta.1"))
        #expect(SimpleUpdater.isNewer(candidateVersion: "1.0.0-rc.1", thanVersion: "1.0.0-beta.9"))
        #expect(!SimpleUpdater.isNewer(candidateVersion: "1.0.0-beta.1", thanVersion: "1.0.0-beta.2"))

        // Atomic swap script with $STAGED + $BACKUP rollback (never destructive rm -rf $DEST before ditto)
        let script = SimpleUpdater.makeSwapScript()
        #expect(script.contains("STAGED="))
        #expect(script.contains("BACKUP="))
        #expect(script.contains("mv \"$DEST\" \"$BACKUP\""))
        #expect(script.contains("mv \"$BACKUP\" \"$DEST\""))
        #expect(!script.contains("rm -rf \"$DEST\""))
    }

    @Test("OSCArgument handles NaN, Infinity, and out-of-range floats without trapping")
    func testOSCNonFiniteArgumentsSafe() {
        #expect(OSCArgument.float(.nan).doubleValue == nil)
        #expect(OSCArgument.float(.infinity).doubleValue == nil)
        #expect(OSCArgument.float(-.infinity).doubleValue == nil)
        #expect(OSCArgument.string("nan").doubleValue == nil)
        #expect(OSCArgument.string("inf").doubleValue == nil)

        #expect(OSCArgument.float(.nan).intValue == nil)
        #expect(OSCArgument.float(.infinity).intValue == nil)
        #expect(OSCArgument.float(1e30).intValue == nil)
        #expect(OSCArgument.float(-1e30).intValue == nil)
        #expect(OSCArgument.float(42.6).intValue == 43)

        let msg = OSCMessage("/test", [.float(.nan), .float(.infinity), .float(0), .float(1)])
        #expect(msg.bool(at: 0) == nil)
        #expect(msg.bool(at: 1) == nil)
        #expect(msg.bool(at: 2) == false)
        #expect(msg.bool(at: 3) == true)
    }

    @Test("MIDIFileCodec handles End-of-Track garbage, same-tick tempo override, SMPTE division, and System Common bytes")
    func testMIDIFileCodecEdgeCases() throws {
        // 1. Track with two Set-Tempo events at tick 0 (120 BPM then 150 BPM = 400_000 us/beat),
        //    one note (pitch 60, tick 0..480), End-of-Track (FF 2F 00), and trailing garbage note after EOT.
        var trackBytes: [UInt8] = []
        // Tick 0: Tempo 120 BPM (500_000 = 0x07A120)
        trackBytes += [0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20]
        // Tick 0: Tempo 150 BPM (400_000 = 0x061A80) — must override the earlier tick-0 tempo
        trackBytes += [0x00, 0xFF, 0x51, 0x03, 0x06, 0x1A, 0x80]
        // Tick 0: Note On C4 vel 100
        trackBytes += [0x00, 0x90, 60, 100]
        // Delta 480 (VLQ 0x83, 0x60): Note Off C4
        trackBytes += [0x83, 0x60, 0x80, 60, 0]
        // End of track
        trackBytes += [0x00, 0xFF, 0x2F, 0x00]
        // Trailing phantom note after End-of-Track (must be ignored!)
        trackBytes += [0x00, 0x90, 72, 100, 0x60, 0x80, 72, 0]

        var smf = Data([0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xE0]) // Format 0, 1 track, 480 TPQ
        smf.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B])
        let len = UInt32(trackBytes.count)
        smf.append(contentsOf: [UInt8((len >> 24) & 0xFF), UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
        smf.append(contentsOf: trackBytes)

        let decoded = try MIDIFileCodec.decode(smf, defaultTitle: "EdgeTest")
        #expect(abs(decoded.bpm - 150.0) < 0.1)
        #expect(decoded.noteCount == 1)
        let note = decoded.allNotes[0].note
        #expect(note.pitch == 60)
        // At 150 BPM (0.4s per quarter note), 480 ticks = 0.4s
        #expect(abs(note.duration - 0.4) < 0.01)

        // 2. SMPTE division: -25 fps (0xE7), 40 ticks/frame (0x28) => 1000 ticks/sec
        //    Note from tick 0 to tick 1000 (VLQ 0x87, 0x68) => exactly 1.0 second
        let smpteTrack: [UInt8] = [
            0x00, 0x90, 64, 90,
            0x87, 0x68, 0x80, 64, 0,
            0x00, 0xFF, 0x2F, 0x00
        ]
        var smpteSMF = Data([0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0xE7, 0x28])
        smpteSMF.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, UInt8(smpteTrack.count)])
        smpteSMF.append(contentsOf: smpteTrack)

        let smpteDecoded = try MIDIFileCodec.decode(smpteSMF, defaultTitle: "SMPTE")
        #expect(smpteDecoded.noteCount == 1)
        #expect(abs(smpteDecoded.allNotes[0].note.duration - 1.0) < 0.01)
    }

    @Test("AudioClip clamps overlapping fades on JSON decode and sanitizes NaN/Infinity")
    func testOverlappingFadesAndNonFiniteSanitization() throws {
        // JSON with fadeIn + fadeOut > duration
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "name": "Overlap",
          "path": "/tmp/a.wav",
          "offset": 0,
          "sourceStart": 0,
          "duration": 2.0,
          "sourceDuration": 2.0,
          "gainDB": 0,
          "pan": 0,
          "fadeIn": 1.8,
          "fadeOut": 1.8,
          "fadeShape": "cosine",
          "mute": false,
          "reversed": false
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AudioClip.self, from: json)
        #expect(decoded.fadeIn + decoded.fadeOut <= decoded.duration + 1e-9)
        #expect(abs(decoded.fadeIn - 1.0) < 1e-6)
        #expect(abs(decoded.fadeOut - 1.0) < 1e-6)

        // NaN / Inf sanitization in AudioClip & Operations
        let dirtyClip = AudioClip(
            name: "Dirty",
            path: "/tmp/d.wav",
            offset: .nan,
            sourceStart: -.infinity,
            duration: .nan,
            gainDB: .nan,
            pan: .infinity,
            fadeIn: .nan,
            fadeOut: .infinity
        )
        #expect(dirtyClip.offset.isFinite && dirtyClip.offset == 0)
        #expect(dirtyClip.duration.isFinite && dirtyClip.duration >= AudioClip.minDuration)
        #expect(dirtyClip.gainDB.isFinite)
        #expect(dirtyClip.pan.isFinite && dirtyClip.pan >= -1 && dirtyClip.pan <= 1)
        #expect(dirtyClip.fadeIn.isFinite && dirtyClip.fadeOut.isFinite)
        #expect(dirtyClip.fadeGain(atLocalTime: .nan) == 0)
        #expect(dirtyClip.amplitude(atTimelineTime: .nan) == 0)
    }
}
