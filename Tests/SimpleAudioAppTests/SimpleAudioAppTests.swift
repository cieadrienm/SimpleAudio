import AppKit
import Foundation
import Testing
@testable import SimpleAudio
@testable import SimpleAudioCore

@Suite("SimpleAudioApp Tests")
struct SimpleAudioAppTests {
    @Test("End-to-end SelfTest suite (TimelineView, Waveforms, Fades, Range Edits, Export, API, OSC)")
    @MainActor
    func testEndToEndSelfTest() throws {
        try SelfTest.run()
    }

    @Test("cutSelection does not delete empty range when clipboard holds stale data")
    @MainActor
    func testCutSelectionEmptyRangeDoesNotDeleteWithStaleClipboard() {
        let model = AppModel()
        let trackID = model.store.project.tracks[0].id
        let clip = AudioClip(name: "A", path: "/tmp/a.wav", offset: 0.0, sourceStart: 0.0, duration: 2.0, sourceDuration: 2.0)
        model.store.perform("Add") { $0.addClip(clip, toTrack: trackID) }
        // Populate stale clipboard from an earlier copy
        model.selectedClips = [clip.id]
        model.copySelection()
        #expect(!model.clipboard.isEmpty)

        // Select an empty range after the clip (3.0...4.0) where nothing exists
        model.selectedClips.removeAll()
        model.selectionRange = 3.0...4.0
        let changeBefore = model.store.changeCount
        model.cutSelection()
        #expect(model.store.changeCount == changeBefore)
        #expect(model.selectionRange == 3.0...4.0)
    }

    @Test("handleKeyDown ignores keys while updater sheet is open")
    @MainActor
    func testHandleKeyDownBlocksWhenUpdaterSheetOpen() {
        let model = AppModel()
        model.showUpdater = true
        let spaceEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        )!
        #expect(model.handleKeyDown(spaceEvent) == false)
    }

    @Test("TimelineView rulerBarLabel uses floor bar numbering without duplicates")
    @MainActor
    func testRulerBarLabelFloorNumbering() {
        let project = AudioProject(bpm: 120.0, timeSignatureNumerator: 4, timeSignatureDenominator: 4)
        // At 120 BPM 4/4, 1 bar = 2.0s, 1 beat = 0.5s
        #expect(TimelineView.rulerBarLabel(for: 0.0, project: project) == "M1")
        #expect(TimelineView.rulerBarLabel(for: 2.0, project: project) == "M2")
        #expect(TimelineView.rulerBarLabel(for: 3.0, project: project) == "M2.3")
        #expect(TimelineView.rulerBarLabel(for: 4.0, project: project) == "M3")
        #expect(TimelineView.rulerBarLabel(for: 5.0, project: project) == "M3.3")
        #expect(TimelineView.rulerBarLabel(for: 6.0, project: project) == "M4")
        #expect(TimelineView.rulerBarLabel(for: 7.0, project: project) == "M4.3")
        #expect(TimelineView.rulerBarLabel(for: 8.0, project: project) == "M5")
    }

    @Test("Command+. triggers stop and rewinds playhead")
    @MainActor
    func testCommandPeriodStopsPlayback() {
        let model = AppModel()
        model.seek(to: 2.5)
        let cmdDot = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: ".",
            charactersIgnoringModifiers: ".",
            isARepeat: false,
            keyCode: 47
        )!
        #expect(model.handleKeyDown(cmdDot) == true)
        #expect(abs(model.playhead - 0.0) < 1e-5)
    }

    @Test("AppModel installs and cleanly removes local key monitor")
    @MainActor
    func testAppModelKeyMonitorCleanup() {
        let model = AppModel()
        #expect(!model.hasKeyMonitor)
        model.installKeyMonitor()
        #expect(model.hasKeyMonitor)
        model.removeKeyMonitor()
        #expect(!model.hasKeyMonitor)
        // Idempotent second removal
        model.removeKeyMonitor()
        #expect(!model.hasKeyMonitor)
    }

    @Test("AppVersion buildDateLabel avoids dangling Build prefix when build number is absent")
    func testAppVersionBuildDateLabelWithoutBuild() {
        let vNoBuild = AppVersion(version: "0.9.1", build: nil, buildDate: "2026-12-11 14:16")
        #expect(vNoBuild.buildDateLabel == "2026-12-11 14:16")
        let vWithBuild = AppVersion(version: "0.9.1", build: "42", buildDate: "2026-12-11 14:16")
        #expect(vWithBuild.buildDateLabel == "Build 42 · 2026-12-11 14:16")
    }
}
