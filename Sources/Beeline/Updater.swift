import AppKit
import Foundation

/// One-click updates: reads a small manifest, downloads the new source, rebuilds on this Mac,
/// and relaunches. Settings, logs, hidden clients and the QuickBooks connection carry over.
///
/// Manifest (JSON) at the URL in Info.plist key `BeelineUpdateManifest`:
///   { "version": "0.4", "build": 4, "source": "https://.../beeline-main.zip", "notes": "What's new" }
@MainActor
final class Updater: ObservableObject {
    struct Release {
        let version: String
        let build: Int
        let source: URL
        let notes: String
    }

    @Published private(set) var available: Release?
    @Published private(set) var status: String?

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    private var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0 }
    private var manifestURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "BeelineUpdateManifest") as? String).flatMap(URL.init(string:))
    }
    private var logURL: URL { Paths.dir.appendingPathComponent("update.log") }

    func check(userInitiated: Bool) async {
        guard let url = manifestURL else {
            if userInitiated { alert("Updates aren't set up yet", "This copy of Beeline has no update address.") }
            return
        }
        do {
            // A fresh query string on every check skips GitHub's few-minute cache of the update file.
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
            let req = URLRequest(url: comps?.url ?? url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let build = (json["build"] as? NSNumber)?.intValue,
                  let source = (json["source"] as? String).flatMap(URL.init(string:)) else {
                throw QBError.unexpected("the update file couldn't be read")
            }
            if let relay = json["authRelay"] as? String, !relay.isEmpty {
                UserDefaults.standard.set(relay, forKey: "authRelay")
            }
            let release = Release(version: json["version"] as? String ?? "\(build)", build: build,
                                  source: source, notes: json["notes"] as? String ?? "")
            if build > currentBuild {
                available = release
                if userInitiated { promptInstall() }
            } else {
                available = nil
                if userInitiated { alert("You're up to date", "Beeline \(currentVersion) is the latest version.") }
            }
        } catch {
            if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    func promptInstall() {
        guard let r = available else { return }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Beeline \(r.version) is ready"
        a.informativeText = (r.notes.isEmpty ? "" : r.notes + "\n\n")
            + "Updating takes about 1\u{2013}2 minutes. Beeline closes, rebuilds and reopens on its own. Your clock in QuickBooks Time keeps running."
        a.addButton(withTitle: "Update Now")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { Task { await install() } }
    }

    func install() async {
        guard let r = available, status == nil else { return }
        status = "Downloading update\u{2026}"
        do {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("beeline-update-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let (downloaded, response) = try await URLSession.shared.download(from: r.source)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw QBError.unexpected("download failed")
            }
            let zip = work.appendingPathComponent("source.zip")
            try fm.moveItem(at: downloaded, to: zip)
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

            guard let script = findBuildScript(in: work) else {
                throw QBError.unexpected("the update didn't include build.command")
            }

            status = "Installing update\u{2026} about 1\u{2013}2 minutes"
            fm.createFile(atPath: logURL.path, contents: nil)
            let logHandle = try FileHandle(forWritingTo: logURL)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script.path]
            p.currentDirectoryURL = script.deletingLastPathComponent()
            var env = ProcessInfo.processInfo.environment
            env["BEELINE_UPDATE"] = "1"
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
            p.environment = env
            // Output goes to a file, so the build keeps running after it closes this copy of Beeline.
            p.standardOutput = logHandle
            p.standardError = logHandle
            p.terminationHandler = { proc in
                let code = proc.terminationStatus
                Task { @MainActor [weak self] in
                    guard let self, code != 0 else { return }
                    self.status = nil
                    self.alert("The update didn't finish",
                               "You're still on Beeline \(self.currentVersion), nothing was changed. Details are in update.log in the Beeline log folder.")
                }
            }
            try p.run()
            // On success, build.command quits this app and opens the new one.
        } catch {
            status = nil
            alert("The update didn't finish", "\(error.localizedDescription). You're still on Beeline \(currentVersion).")
        }
    }

    private func findBuildScript(in dir: URL) -> URL? {
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        while let url = e?.nextObject() as? URL {
            if url.lastPathComponent == "build.command" { return url }
        }
        return nil
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw QBError.unexpected("\(tool) failed (\(p.terminationStatus))") }
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
