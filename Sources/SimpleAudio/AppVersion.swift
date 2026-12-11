import Foundation

/// Version, build number, and build date reported by SimpleAudio (status bar, About sheet, HTTP API, `--version`).
/// Stamped into the bundle's `Info.plist` by `Scripts/bundle.sh`.
struct AppVersion: Equatable, CustomStringConvertible, Sendable {
    static let defaultVersion = "0.9.1"

    /// `CFBundleShortVersionString`, e.g. `"0.9.0"`.
    let version: String
    /// `CFBundleVersion` (commit count at bundle time); nil outside a `.app` bundle.
    let build: String?
    /// `CFBundleBuildDate` (`YYYY-MM-DD HH:mm`), falling back to executable modification date.
    let buildDate: String?

    init(version: String = Self.defaultVersion, build: String? = nil, buildDate: String? = nil) {
        self.version = version
        self.build = build
        self.buildDate = buildDate ?? Self.executableModificationDateString()
    }

    init(infoDictionary info: [String: Any]?) {
        func value(_ key: String) -> String? {
            guard let s = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty,
                  !s.hasPrefix("@") else { return nil }
            return s
        }
        self.init(
            version: value("CFBundleShortVersionString") ?? Self.defaultVersion,
            build: value("CFBundleVersion"),
            buildDate: value("CFBundleBuildDate")
        )
    }

    static let current = AppVersion(infoDictionary: Bundle.main.infoDictionary)

    static func executableModificationDateString() -> String? {
        guard let url = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }

    /// `"0.9.0 (2)"`, or `"0.9.0"` outside a bundle.
    var description: String {
        build.map { "\(version) (\($0))" } ?? version
    }

    /// Status bar & About badge: `"v0.9.0 (2)"` or `"v0.9.0"`.
    var shortLabel: String {
        version.hasPrefix("v") ? description : "v\(description)"
    }

    var buildDateLabel: String {
        switch (build, buildDate) {
        case let (b?, d?): return "Build \(b) · \(d)"
        case let (nil, d?): return "Build · \(d)"
        case let (b?, nil): return "Build \(b)"
        case (nil, nil): return ""
        }
    }

    /// `--version`: `"SimpleAudio 0.9.0 (2) — 2026-11-09 14:15"`.
    var cliLine: String {
        if let d = buildDate { return "SimpleAudio \(description) — \(d)" }
        return "SimpleAudio \(description)"
    }

    /// Prints `SimpleAudio X.Y.Z (N)` and exits 0 when launched with `--version` or `-v`.
    static func runIfRequested(arguments: [String] = CommandLine.arguments) {
        guard arguments.dropFirst().contains("--version") || arguments.dropFirst().contains("-v") else {
            return
        }
        print(current.cliLine)
        exit(0)
    }
}
