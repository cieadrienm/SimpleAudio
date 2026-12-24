import AppKit
import CryptoKit
import Foundation
import Observation

/// Lightweight, zero-dependency self-updater for SimpleAudio.
/// Supports both a static JSON manifest (`SimpleUpdateURL` / `SIMPLE_UPDATE_URL` / `UserDefaults`)
/// and the GitHub Releases API (`https://api.github.com/repos/cieadrienm/SimpleAudio/releases/latest`),
/// with SHA-256 + Apple `codesign` verification and atomic `.app` replacement.
@Observable
@MainActor
public final class SimpleUpdater {
    public struct ReleaseInfo: Equatable, Codable, Sendable {
        public var version: String
        public var build: Int?
        public var downloadURL: URL
        public var sha256: String?
        public var notesFR: String?
        public var notesEN: String?
        public var htmlURL: URL?

        public init(
            version: String,
            build: Int? = nil,
            downloadURL: URL,
            sha256: String? = nil,
            notesFR: String? = nil,
            notesEN: String? = nil,
            htmlURL: URL? = nil
        ) {
            self.version = version
            self.build = build
            self.downloadURL = downloadURL
            self.sha256 = sha256
            self.notesFR = notesFR
            self.notesEN = notesEN
            self.htmlURL = htmlURL
        }

        public var localizedNotes: String {
            if Localization.isEnglish {
                if let en = notesEN, !en.isEmpty { return en }
                if let fr = notesFR, !fr.isEmpty { return fr }
            } else {
                if let fr = notesFR, !fr.isEmpty { return fr }
                if let en = notesEN, !en.isEmpty { return en }
            }
            return L("Mise à jour de maintenance et d'améliorations.", "Maintenance and feature update.")
        }
    }

    public enum State: Equatable, Sendable {
        case idle
        case checking
        case upToDate(String)
        case updateAvailable(ReleaseInfo)
        case downloading(Double)
        case installing
        case failed(String)
    }

    public let appName: String
    public let bundleID: String
    public let githubRepo: String
    public let currentVersion: String
    public let currentBuild: Int
    private let defaultsPrefix: String

    public var state: State = .idle
    public var autoCheckOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckOnLaunch, forKey: defaultsPrefix + "autoCheckUpdates")
        }
    }

    public var availableRelease: ReleaseInfo? {
        if case .updateAvailable(let rel) = state { return rel }
        return nil
    }

    public init(
        appName: String = "SimpleAudio",
        bundleID: String = "net.cieadrienm.simpleaudio",
        githubRepo: String = "cieadrienm/SimpleAudio",
        currentVersion: String? = nil,
        currentBuild: Int? = nil,
        startAutoCheck: Bool = true
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.githubRepo = githubRepo
        self.defaultsPrefix = "\(bundleID)."
        let rawVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersion = currentVersion
            ?? ((rawVersion?.isEmpty == false && rawVersion?.hasPrefix("@") == false) ? rawVersion! : "0.9.1")
        let rawBuild = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentBuild = currentBuild
            ?? (rawBuild.flatMap(Int.init))
            ?? 1

        if UserDefaults.standard.object(forKey: defaultsPrefix + "autoCheckUpdates") == nil {
            self.autoCheckOnLaunch = true
        } else {
            self.autoCheckOnLaunch = UserDefaults.standard.bool(forKey: defaultsPrefix + "autoCheckUpdates")
        }

        if startAutoCheck && self.autoCheckOnLaunch && !Self.isHeadlessOrTestEnvironment() {
            let lastCheck = UserDefaults.standard.double(forKey: defaultsPrefix + "lastUpdateCheckTimestamp")
            let now = Date().timeIntervalSince1970
            if now - lastCheck >= 86_400 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2.5))
                    self?.checkForUpdates(silent: true)
                }
            }
        }
    }

    public nonisolated static func isHeadlessOrTestEnvironment(arguments: [String] = CommandLine.arguments) -> Bool {
        let flags: Set<String> = ["--self-test", "--snapshot", "--version", "-v"]
        if arguments.dropFirst().contains(where: { flags.contains($0) }) {
            return true
        }
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["SIMPLE_SKIP_UPDATE_CHECK"] == "1" {
            return true
        }
        if let first = arguments.first,
           first.contains("swiftpm-testing-helper") || first.contains("xctest") {
            return true
        }
        return false
    }

    // MARK: - Feed URL Resolution

    public var configuredFeedURL: URL {
        if let env = ProcessInfo.processInfo.environment["SIMPLE_UPDATE_URL"],
           !env.isEmpty, let url = URL(string: env) {
            return url
        }
        if let custom = UserDefaults.standard.string(forKey: defaultsPrefix + "updateURL"),
           !custom.isEmpty, let url = URL(string: custom) {
            return url
        }
        if let plistURL = Bundle.main.infoDictionary?["SimpleUpdateURL"] as? String,
           !plistURL.isEmpty, let url = URL(string: plistURL) {
            return url
        }
        return URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest")!
    }

    // MARK: - Version Comparison & Feed Parsing

    /// Compares two semantic version strings (including SemVer 2.0 pre-release identifiers and optional build numbers).
    /// Returns `true` iff `(candidateVersion, candidateBuild)` is strictly newer than `(currentVersion, currentBuild)`.
    public nonisolated static func isNewer(
        candidateVersion: String,
        candidateBuild: Int? = nil,
        thanVersion currentVersion: String,
        currentBuild: Int? = nil
    ) -> Bool {
        let cand = parseSemVer(candidateVersion)
        let curr = parseSemVer(currentVersion)
        let count = max(cand.core.count, curr.core.count)
        for i in 0..<count {
            let a = i < cand.core.count ? cand.core[i] : 0
            let b = i < curr.core.count ? curr.core[i] : 0
            if a != b { return a > b }
        }
        // Per SemVer 2.0.0: a release without pre-release has higher precedence than a pre-release
        switch (cand.prerelease.isEmpty, curr.prerelease.isEmpty) {
        case (true, false): return true
        case (false, true): return false
        case (false, false):
            let pCount = max(cand.prerelease.count, curr.prerelease.count)
            for i in 0..<pCount {
                if i >= cand.prerelease.count { return false }
                if i >= curr.prerelease.count { return true }
                let a = cand.prerelease[i]
                let b = curr.prerelease[i]
                if a == b { continue }
                switch (Int(a), Int(b)) {
                case let (ai?, bi?): return ai > bi
                case (.some, .none): return false
                case (.none, .some): return true
                case (.none, .none): return a > b
                }
            }
        case (true, true):
            break
        }
        if let cb = candidateBuild, let curB = currentBuild {
            return cb > curB
        }
        return false
    }

    private nonisolated static func parseSemVer(_ raw: String) -> (core: [Int], prerelease: [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let noBuild = trimmed.split(separator: "+", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = noBuild.split(separator: "-", maxSplits: 1)
        let coreStr = parts.first.map(String.init) ?? noBuild
        let core = coreStr.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let pre = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        return (core, pre)
    }

    /// Parses either a custom JSON manifest (single-app or multi-app keyed by `bundleID`) or a GitHub Release JSON payload.
    public nonisolated static func parseRelease(
        from data: Data,
        bundleID: String = "net.cieadrienm.simpleaudio",
        appName: String = "SimpleAudio"
    ) throws -> ReleaseInfo {
        let json = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = json as? [String: Any] else {
            throw NSError(domain: "SimpleUpdater", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("Réponse JSON de mise à jour invalide.", "Invalid update JSON response.")
            ])
        }

        // Case 1: Multi-app family manifest keyed by bundleID or appName
        if let sub = (dict[bundleID] as? [String: Any]) ?? (dict[appName] as? [String: Any]) {
            return try parseManifestDictionary(sub)
        }

        // Case 2: Direct manifest dictionary (`{"version": "...", "url": "..."}`)
        if dict["version"] != nil, (dict["url"] != nil || dict["download_url"] != nil) {
            return try parseManifestDictionary(dict)
        }

        // Case 3: GitHub Releases API (`tag_name`, `assets`, `body`)
        if let tagName = dict["tag_name"] as? String {
            let cleanVersion = tagName.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
            let body = dict["body"] as? String
            let htmlURL = (dict["html_url"] as? String).flatMap(URL.init(string:))
            let assets = dict["assets"] as? [[String: Any]] ?? []

            let matchingAsset = assets.first { asset in
                guard let name = (asset["name"] as? String)?.lowercased() else { return false }
                return name.hasSuffix(".zip") && name.contains(appName.lowercased())
            } ?? assets.first { asset in
                guard let name = (asset["name"] as? String)?.lowercased() else { return false }
                return name.hasSuffix(".zip")
            }

            if let asset = matchingAsset,
               let urlStr = asset["browser_download_url"] as? String,
               let url = URL(string: urlStr) {
                return ReleaseInfo(
                    version: cleanVersion,
                    build: nil,
                    downloadURL: url,
                    sha256: extractSHA256(from: body),
                    notesFR: body,
                    notesEN: body,
                    htmlURL: htmlURL
                )
            }
        }

        throw NSError(domain: "SimpleUpdater", code: 2, userInfo: [
            NSLocalizedDescriptionKey: L("Aucune archive .zip de mise à jour trouvée.", "No update .zip archive found.")
        ])
    }

    private nonisolated static func parseManifestDictionary(_ dict: [String: Any]) throws -> ReleaseInfo {
        guard let version = dict["version"] as? String,
              let urlStr = (dict["url"] as? String) ?? (dict["download_url"] as? String),
              let url = URL(string: urlStr) else {
            throw NSError(domain: "SimpleUpdater", code: 3, userInfo: [
                NSLocalizedDescriptionKey: L("Manifeste de mise à jour incomplet.", "Incomplete update manifest.")
            ])
        }
        let build = (dict["build"] as? Int) ?? (dict["build"] as? String).flatMap(Int.init)
        let sha256 = (dict["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesFR = (dict["notes_fr"] as? String) ?? (dict["notes"] as? String)
        let notesEN = (dict["notes_en"] as? String) ?? (dict["notes"] as? String)
        let htmlURL = (dict["html_url"] as? String).flatMap(URL.init(string:))
        return ReleaseInfo(
            version: version.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression),
            build: build,
            downloadURL: url,
            sha256: sha256?.isEmpty == true ? nil : sha256,
            notesFR: notesFR,
            notesEN: notesEN,
            htmlURL: htmlURL
        )
    }

    private nonisolated static func extractSHA256(from text: String?) -> String? {
        guard let text else { return nil }
        let pattern = "(?i)sha256\\s*[:=]\\s*([0-9a-f]{64})"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).lowercased()
    }

    public nonisolated static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public nonisolated static func verifySHA256(of data: Data, expected: String?) -> Bool {
        guard let expected = expected?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !expected.isEmpty else {
            return true
        }
        return sha256Hex(of: data) == expected
    }

    // MARK: - Network Check & Atomic Installation

    public func checkForUpdates(silent: Bool = false) {
        if !silent {
            state = .checking
        }
        let feedURL = configuredFeedURL
        let bundleID = self.bundleID
        let appName = self.appName
        let currentVersion = self.currentVersion
        let currentBuild = self.currentBuild
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: defaultsPrefix + "lastUpdateCheckTimestamp")

        Task.detached(priority: .utility) {
            do {
                var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
                request.setValue("application/vnd.github+json, application/json", forHTTPHeaderField: "Accept")
                request.setValue("\(appName)/\(currentVersion)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                    await MainActor.run {
                        if !silent {
                            self.state = .upToDate(currentVersion)
                        }
                    }
                    return
                }
                let release = try Self.parseRelease(from: data, bundleID: bundleID, appName: appName)
                let newer = Self.isNewer(
                    candidateVersion: release.version,
                    candidateBuild: release.build,
                    thanVersion: currentVersion,
                    currentBuild: currentBuild
                )
                await MainActor.run {
                    if newer {
                        self.state = .updateAvailable(release)
                    } else if !silent {
                        self.state = .upToDate(currentVersion)
                    }
                }
            } catch {
                await MainActor.run {
                    if !silent {
                        self.state = .failed(error.localizedDescription)
                    }
                }
            }
        }
    }

    public func downloadAndInstall(_ release: ReleaseInfo) {
        state = .downloading(0.1)
        let appName = self.appName
        Task.detached(priority: .userInitiated) {
            do {
                let (zipData, _) = try await URLSession.shared.data(from: release.downloadURL)
                await MainActor.run { self.state = .downloading(0.75) }

                if let expectedSHA = release.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !expectedSHA.isEmpty {
                    let actualSHA = Self.sha256Hex(of: zipData)
                    guard actualSHA == expectedSHA else {
                        throw NSError(domain: "SimpleUpdater", code: 10, userInfo: [
                            NSLocalizedDescriptionKey: L(
                                "Empreinte SHA-256 invalide (attendu \(expectedSHA.prefix(10))…, reçu \(actualSHA.prefix(10))…).",
                                "SHA-256 checksum mismatch (expected \(expectedSHA.prefix(10))…, got \(actualSHA.prefix(10))…)."
                            )
                        ])
                    }
                }

                await MainActor.run { self.state = .installing }

                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("SimpleUpdater-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
                let zipFile = tempRoot.appendingPathComponent("\(appName).zip")
                let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
                try zipData.write(to: zipFile, options: .atomic)

                try Self.runProcess("/usr/bin/ditto", arguments: ["-x", "-k", zipFile.path, extractDir.path])

                guard let newAppURL = Self.findAppBundle(in: extractDir, preferredName: "\(appName).app") else {
                    throw NSError(domain: "SimpleUpdater", code: 11, userInfo: [
                        NSLocalizedDescriptionKey: L("Aucun bundle .app trouvé dans l'archive.", "No .app bundle found in archive.")
                    ])
                }

                try Self.verifyCodeSignature(of: newAppURL)

                let destURL = Self.targetInstallURL(appName: appName)
                let logFile = Self.updateLogURL(appName: appName)
                Self.appendUpdateLog(
                    "Starting install of \(appName) v\(release.version) (build \(release.build.map(String.init) ?? "-")) from \(newAppURL.path) -> \(destURL.path)",
                    to: logFile
                )
                try Self.installBundleAtomically(from: newAppURL, to: destURL, logFile: logFile)
                try? FileManager.default.removeItem(at: tempRoot)
                try Self.launchRelaunchScript(destURL: destURL, logFile: logFile)

                await MainActor.run {
                    NSApp.terminate(nil)
                }
            } catch {
                await MainActor.run {
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    public nonisolated static func resolveInstallTarget(currentBundleURL: URL, appName: String) -> URL {
        let fallback = URL(fileURLWithPath: "/Applications/\(appName).app")
        guard currentBundleURL.pathExtension == "app" else { return fallback }
        if currentBundleURL.path.contains("/AppTranslocation/") { return fallback }
        if let values = try? currentBundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true { return fallback }
        return currentBundleURL
    }

    private nonisolated static func targetInstallURL(appName: String) -> URL {
        resolveInstallTarget(currentBundleURL: Bundle.main.bundleURL, appName: appName)
    }

    public struct InstalledBundleInfo: Equatable, Sendable {
        public let version: String
        public let build: Int?
        public let executableName: String?
    }

    public nonisolated static func readBundleInfo(at appURL: URL) -> InstalledBundleInfo? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String else { return nil }
        let build = (plist["CFBundleVersion"] as? String).flatMap(Int.init) ?? (plist["CFBundleVersion"] as? Int)
        return InstalledBundleInfo(version: version, build: build, executableName: plist["CFBundleExecutable"] as? String)
    }

    public nonisolated static func updateLogURL(appName: String) -> URL {
        let safeName = appName.replacingOccurrences(of: "/", with: "-")
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SimpleUpdater", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        return logsDir.appendingPathComponent("\(safeName).log")
    }

    public nonisolated static func appendUpdateLog(_ message: String, to logFile: URL) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: logFile.path),
           let size = attrs[.size] as? UInt64, size > 262_144 { try? fm.removeItem(at: logFile) }
        if fm.fileExists(atPath: logFile.path), let handle = try? FileHandle(forWritingTo: logFile) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logFile, options: .atomic)
        }
    }

    private nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM)) { return true }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileWriteVolumeReadOnlyError) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, isPermissionError(underlying) { return true }
        let msg = ns.localizedDescription.lowercased()
        return msg.contains("permission denied") || msg.contains("operation not permitted") || msg.contains("not permitted")
    }

    private nonisolated static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    public nonisolated static func installBundleAtomically(
        from newAppURL: URL,
        to destURL: URL,
        logFile: URL,
        allowAdminFallback: Bool = true
    ) throws {
        guard let expectedInfo = readBundleInfo(at: newAppURL) else {
            throw NSError(domain: "SimpleUpdater", code: 13, userInfo: [
                NSLocalizedDescriptionKey: L("Info.plist manquant ou invalide dans la mise à jour téléchargée.", "Missing or invalid Info.plist in downloaded update.")
            ])
        }
        _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", newAppURL.path])
        let fm = FileManager.default
        let parentDir = destURL.deletingLastPathComponent()
        let stagedURL = parentDir.appendingPathComponent(".\(destURL.lastPathComponent).staging-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stagedURL) }
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            try runProcess("/usr/bin/ditto", arguments: [newAppURL.path, stagedURL.path])
            _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedURL.path])
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: stagedURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            } else {
                try fm.moveItem(at: stagedURL, to: destURL)
            }
            appendUpdateLog("In-process atomic swap succeeded at \(destURL.path)", to: logFile)
        } catch {
            try? fm.removeItem(at: stagedURL)
            appendUpdateLog("In-process swap failed: \(error.localizedDescription)", to: logFile)
            guard allowAdminFallback && isPermissionError(error) else { throw error }
            appendUpdateLog("Retrying atomic swap with administrator privileges...", to: logFile)
            try installBundleWithAdminPrivileges(from: newAppURL, to: destURL)
            appendUpdateLog("Administrator-privileged swap succeeded at \(destURL.path)", to: logFile)
        }
        guard let installedInfo = readBundleInfo(at: destURL),
              installedInfo.version == expectedInfo.version,
              (expectedInfo.build == nil || installedInfo.build == expectedInfo.build) else {
            let actual = readBundleInfo(at: destURL)
            let detail = "expected v\(expectedInfo.version) (\(expectedInfo.build.map(String.init) ?? "-")), found v\(actual?.version ?? "?") (\(actual?.build.map(String.init) ?? "-"))"
            appendUpdateLog("Post-swap verification FAILED: \(detail)", to: logFile)
            throw NSError(domain: "SimpleUpdater", code: 14, userInfo: [
                NSLocalizedDescriptionKey: L("Le remplacement du bundle n'a pas pris effet (\(detail)). Journal : \(logFile.path)", "Bundle replacement did not take effect (\(detail)). Log: \(logFile.path)")
            ])
        }
        if let execName = installedInfo.executableName, !execName.isEmpty {
            let execPath = destURL.appendingPathComponent("Contents/MacOS/\(execName)").path
            guard fm.isExecutableFile(atPath: execPath) else {
                appendUpdateLog("Post-swap verification FAILED: missing executable \(execPath)", to: logFile)
                throw NSError(domain: "SimpleUpdater", code: 15, userInfo: [
                    NSLocalizedDescriptionKey: L("Exécutable manquant après installation (\(execName)). Journal : \(logFile.path)", "Executable missing after installation (\(execName)). Log: \(logFile.path)")
                ])
            }
        }
        appendUpdateLog("Verified on disk: v\(installedInfo.version) (build \(installedInfo.build.map(String.init) ?? "-"))", to: logFile)
    }

    private nonisolated static func installBundleWithAdminPrivileges(from newAppURL: URL, to destURL: URL) throws {
        let src = shellQuote(newAppURL.path)
        let dst = shellQuote(destURL.path)
        let dstNew = shellQuote(destURL.path + ".new")
        let dstBak = shellQuote(destURL.path + ".bak")
        let shellCmd = """
        set -eu
        rm -rf \(dstNew) \(dstBak)
        /usr/bin/ditto \(src) \(dstNew)
        /usr/bin/xattr -dr com.apple.quarantine \(dstNew) 2>/dev/null || true
        if [ -e \(dst) ]; then mv \(dst) \(dstBak); fi
        if mv \(dstNew) \(dst); then
          rm -rf \(dstBak) 2>/dev/null || true
          /usr/sbin/chown -R \(getuid()):\(getgid()) \(dst) 2>/dev/null || true
        else
          if [ -e \(dstBak) ]; then mv \(dstBak) \(dst) 2>/dev/null || true; fi
          rm -rf \(dstNew) 2>/dev/null || true
          exit 1
        fi
        """
        try runProcess("/usr/bin/osascript", arguments: ["-e", "do shell script \"\(appleScriptEscape(shellCmd))\" with administrator privileges"])
    }

    private nonisolated static func findAppBundle(in directory: URL, preferredName: String) -> URL? {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let exact = items.first(where: { $0.lastPathComponent == preferredName }) {
                return exact
            }
            if let anyApp = items.first(where: { $0.pathExtension == "app" }) {
                return anyApp
            }
        }
        return nil
    }

    private nonisolated static func verifyCodeSignature(of appURL: URL) throws {
        try runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])

        let currentAppURL = Bundle.main.bundleURL
        if currentAppURL.pathExtension == "app",
           let currentTeam = teamIdentifier(of: currentAppURL),
           !currentTeam.isEmpty,
           currentTeam != "not set" {
            let newTeam = teamIdentifier(of: appURL)
            guard newTeam == currentTeam else {
                throw NSError(domain: "SimpleUpdater", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: L(
                        "Certificat développeur différent (\(newTeam ?? "inconnu") ≠ \(currentTeam)).",
                        "Developer certificate mismatch (\(newTeam ?? "unknown") ≠ \(currentTeam))."
                    )
                ])
            }
        }
    }

    private nonisolated static func teamIdentifier(of appURL: URL) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dv", appURL.path]
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        // Drain stderr before waitUntilExit() so >64 KB output can never deadlock.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        for line in output.split(separator: "\n") where line.hasPrefix("TeamIdentifier=") {
            return String(line.dropFirst("TeamIdentifier=".count))
        }
        return nil
    }

    private nonisolated static func runProcess(_ path: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        // Drain stderr before waitUntilExit() so >64 KB output can never deadlock.
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? ""
            throw NSError(domain: "SimpleUpdater", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? L("Échec de la commande \(path)", "Command \(path) failed")
                    : errText.trimmingCharacters(in: .whitespacesAndNewlines)
            ])
        }
    }

    public nonisolated static func makeSwapScript() -> String {
        """
        set -eu
        trap '' HUP
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        if kill -0 "$PID" 2>/dev/null; then exit 1; fi
        STAGED="${DEST}.new"
        BACKUP="${DEST}.bak"
        rm -rf "$STAGED" "$BACKUP"
        /usr/bin/ditto "$NEW_APP" "$STAGED"
        /usr/bin/xattr -dr com.apple.quarantine "$STAGED" 2>/dev/null || true
        if [ -e "$DEST" ]; then
            mv "$DEST" "$BACKUP"
        fi
        if mv "$STAGED" "$DEST"; then
            rm -rf "$BACKUP" 2>/dev/null || true
        else
            if [ -e "$BACKUP" ]; then mv "$BACKUP" "$DEST" 2>/dev/null || true; fi
            rm -rf "$STAGED" "$TEMP_DIR" 2>/dev/null || true
            exit 1
        fi
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null || true
        /usr/bin/open -n "$DEST"
        rm -rf "$TEMP_DIR" 2>/dev/null || true
        """
    }

    public nonisolated static func makeRelaunchScript(pid: Int32, destURL: URL, logFile: URL) -> String {
        let dst = shellQuote(destURL.path)
        let log = shellQuote(logFile.path)
        return """
        trap '' HUP
        exec >> \(log) 2>&1
        i=0
        while kill -0 \(pid) 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        if kill -0 \(pid) 2>/dev/null; then
            echo "[SimpleUpdater] Process \(pid) still alive after timeout; aborting relaunch."
            exit 1
        fi
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \(dst) 2>/dev/null || true
        /usr/bin/open -n \(dst)
        """
    }

    private nonisolated static func launchRelaunchScript(destURL: URL, logFile: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", makeRelaunchScript(pid: ProcessInfo.processInfo.processIdentifier, destURL: destURL, logFile: logFile)]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }
}
