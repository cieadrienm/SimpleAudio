import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    static func captureMainWindowPNG(model: AppModel, size: CGSize = CGSize(width: 1280, height: 780)) -> Data? {
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width >= 400 }),
           let contentView = window.contentView {
            contentView.layoutSubtreeIfNeeded()
            contentView.displayIfNeeded()
            if let data = renderPNG(of: contentView) {
                return data
            }
        }
        return renderOffscreenPNG(model: model, size: size)
    }

    static func renderOffscreenPNG(model: AppModel, size: CGSize = CGSize(width: 1280, height: 780)) -> Data? {
        renderViewPNG(ContentView(model: model), size: size)
    }

    static func renderViewPNG<V: View>(_ rootView: V, size: CGSize) -> Data? {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        return renderPNG(of: hosting)
    }

    static func renderPNG(of view: NSView) -> Data? {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        view.cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    static func runCLISnapshot(outputPath: String, inputPath: String?, viewName: String? = nil) -> Never {
        let model = AppModel()
        let viewKey = viewName?.lowercased() ?? "main"

        let png: Data?
        switch viewKey {
        case "about":
            png = renderViewPNG(
                AboutSheet(
                    apiPort: model.apiPort,
                    apiListening: true,
                    oscPort: model.oscInputPort,
                    oscListening: true,
                    availableUpdateVersion: nil,
                    openHelp: {},
                    openUpdates: {},
                    close: {}
                ),
                size: CGSize(width: 650, height: 500)
            )
        case "help":
            png = renderViewPNG(
                HelpManualSheet(openShortcuts: {}, close: {}),
                size: CGSize(width: 760, height: 520)
            )
        case "shortcuts":
            png = renderViewPNG(
                ShortcutsSheet(close: {}),
                size: CGSize(width: 890, height: 525)
            )
        case "settings", "preferences":
            png = renderViewPNG(
                PreferencesView(model: model, onReconnectNetwork: {}),
                size: CGSize(width: 460, height: 500)
            )
        case "export":
            model.loadHybridDemoProject()
            model.selectionRange = 1.0...3.0
            png = renderViewPNG(
                ExportSheet(model: model),
                size: CGSize(width: 410, height: 470)
            )
        case "welcome":
            png = renderViewPNG(
                ContentView(model: model),
                size: CGSize(width: 1280, height: 780)
            )
        case "compact":
            model.loadHybridDemoProject()
            if let midiTrack = model.store.project.tracks.first(where: \.isMIDI) {
                model.selectedTrackID = midiTrack.id
            }
            model.selectionRange = 1.0...3.0
            model.seek(to: 2.0)
            png = renderOffscreenPNG(model: model, size: CGSize(width: 1024, height: 680))
        default:
            if let inputPath, !inputPath.isEmpty {
                let url = URL(fileURLWithPath: (inputPath as NSString).expandingTildeInPath)
                if FileManager.default.fileExists(atPath: url.path) {
                    model.open(url)
                } else {
                    model.loadHybridDemoProject()
                }
            } else {
                model.loadHybridDemoProject()
            }
            // Highlight a MIDI track + clip + time selection range so the snapshot shows both Audio waveforms & MIDI Piano-Roll
            if let midiTrack = model.store.project.tracks.first(where: \.isMIDI) {
                model.selectedTrackID = midiTrack.id
                if let firstNote = midiTrack.notes.first {
                    model.selectedNotes = [firstNote.id]
                }
            } else if let firstClip = model.store.project.allClips.first?.clip {
                model.selectedClips = [firstClip.id]
            }
            model.selectionRange = 1.0...3.0
            model.seek(to: 2.0)
            png = renderOffscreenPNG(model: model)
        }

        guard let png else {
            fputs("snapshot error: failed to render PNG\n", stderr)
            exit(1)
        }
        let outURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: outURL, options: .atomic)
            print("Snapshot written to \(outURL.path) (\(png.count) bytes)")
            exit(0)
        } catch {
            fputs("snapshot error: \(error)\n", stderr)
            exit(1)
        }
    }
}
