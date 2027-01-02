import AppKit
import CryptoKit

struct Release: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
        let digest: String?
        let browserDownloadUrl: String
    }
    let tagName: String
    let assets: [Asset]

    var version: String { String(tagName.dropFirst()) }

    var asset: Asset? {
        #if arch(arm64)
        let name = "Termy-\(version)-arm64.zip"
        #else
        let name = "Termy-\(version)-x86_64.zip"
        #endif
        return assets.first {
            $0.name == name && $0.digest?.hasPrefix("sha256:") == true
                && $0.browserDownloadUrl == "https://github.com/whale9820/termy/releases/download/\(tagName)/\(name)"
        }
    }

    static func newer(_ data: Data, than current: String) throws -> Release? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Release.self, from: data),
              release.tagName.range(of: #"^v\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
            throw Issue("GitHub returned an unexpected answer about the latest release.")
        }
        guard current.compare(release.version, options: .numeric) == .orderedAscending else { return nil }
        return release.asset == nil ? nil : release
    }

    static func latest(than current: String) throws -> Release? {
        try newer(run("/usr/bin/curl", curl + ["--max-time", "20", "https://api.github.com/repos/whale9820/termy/releases/latest"],
                      "Could not reach GitHub to check for updates."), than: current)
    }

    func stage(for app: URL) throws -> URL {
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Issue("Termy can’t replace itself here. Move it to Applications, open it again and retry.")
        }
        guard let asset else { throw Issue("This release has no download for this Mac.") }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let archive = folder.appending(path: asset.name)
            _ = try Self.run("/usr/bin/curl", Self.curl + ["--max-time", "300", "-o", archive.path, asset.browserDownloadUrl],
                             "Could not download the update.")
            return try unpack(archive, digest: asset.digest ?? "", in: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func unpack(_ archive: URL, digest: String, in folder: URL) throws -> URL {
        let invalid = "The downloaded update failed its safety check and was not installed."
        let hash = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:" + hash else { throw Issue(invalid) }
        _ = try Self.run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path], invalid)
        let app = folder.appending(path: "Termy.app")
        _ = try Self.run("/usr/bin/codesign", ["--verify", "--strict", app.path], invalid)
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == "app.termy.ssh",
              info?["CFBundleShortVersionString"] as? String == version else { throw Issue(invalid) }
        return app
    }

    private static let curl = ["-q", "-fsSL", "--proto", "=https", "--max-filesize", "100000000"]

    private static func run(_ tool: String, _ arguments: [String], _ message: String) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Issue(message) }
        return data
    }
}

@MainActor
final class Updater {
    private(set) var release: Release?
    private(set) var busy = false
    private var staged: URL?
    private var checked = Date.distantPast
    private var restart = false
    var changed: (() -> Void)?

    private var current: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    func poll() {
        guard Preferences.checkUpdates, release == nil, Date().timeIntervalSince(checked) > 6 * 3600 else { return }
        check(quiet: true)
    }

    func check(quiet: Bool) {
        guard !busy, let current else { return }
        if !quiet && staged != nil { return install() }
        busy = true
        checked = Date()
        Task {
            let result = await Task.detached { Result { try Release.latest(than: current) } }.value
            busy = false
            if case .success(let found) = result, staged == nil, found != release {
                release = found
                changed?()
            }
            guard !quiet else { return }
            switch result {
            case .failure(let error): report(error)
            case .success(nil):
                let alert = NSAlert()
                alert.messageText = "Termy is up to date"
                alert.informativeText = "You have the latest version, \(current)."
                notify(alert)
            case .success: install()
            }
        }
    }

    func reauthorize() {
        guard let current, Preferences.askReauthorize, Preferences.authorizedVersion != current else { return }
        Preferences.authorizedVersion = current
        let alert = NSAlert()
        alert.messageText = "Reauthorize permissions?"
        alert.informativeText = "macOS forgets Termy’s file permissions with each new version. Termy can ask for them all now, so commands aren’t interrupted later: Desktop, Documents, Downloads, cloud storage and connected drives."
        for title in ["Yes", "No", "Never Ask Again"] { alert.addButton(withTitle: title) }
        alert.buttons[1].keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: Self.requestPermissions()
        case .alertThirdButtonReturn: Preferences.askReauthorize = false
        default: break
        }
    }

    nonisolated static func requestPermissions() {
        Task.detached {
            for folder in protectedFolders() { _ = try? FileManager.default.contentsOfDirectory(atPath: folder.path) }
        }
    }

    nonisolated static func protectedFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser, volumes: URL = URL(fileURLWithPath: "/Volumes")) -> [URL] {
        let fixed = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs"].map { home.appending(path: $0) }
        return fixed + [home.appending(path: "Library/CloudStorage"), volumes].flatMap { parent in
            ((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { parent.appending(path: $0) }
        }
    }

    func install() {
        guard !busy, let release else { return }
        guard confirm("Update to Termy \(release.version)?", "Termy downloads the update from GitHub, then restarts to finish.", "Update") else { return }
        if staged != nil { return quit() }
        busy = true
        changed?()
        let app = Bundle.main.bundleURL
        Task {
            let result = await Task.detached { Result { try release.stage(for: app) } }.value
            busy = false
            changed?()
            switch result {
            case .failure(let error): report(error)
            case .success(let url):
                staged = url
                quit()
            }
        }
    }

    private func quit() {
        restart = true
        NSApp.terminate(nil)
        restart = false
    }

    func finish() {
        guard let staged else { return }
        let app = Bundle.main.bundleURL
        do { try Self.replace(app, with: staged) } catch { report(error) }
        try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        guard restart else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$1\"", String(getpid()), app.path]
        try? process.run()
    }

    nonisolated static func replace(_ app: URL, with staged: URL) throws {
        _ = try FileManager.default.replaceItemAt(app, withItemAt: staged, options: .usingNewMetadataOnly)
    }
}
