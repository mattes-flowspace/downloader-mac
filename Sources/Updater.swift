import SwiftUI
import AppKit

/// Checks GitHub for a newer app release and for a newer yt-dlp, and installs either.
@MainActor
final class Updater: ObservableObject {
    struct AppRelease { let version: String; let download: URL; let page: URL }

    @Published var appUpdate: AppRelease?
    @Published var engineVersion: String?        // installed yt-dlp
    @Published var engineLatest: String?         // latest yt-dlp on GitHub, if newer
    @Published var busy: String?                 // non-nil while installing
    @Published var message: String?              // result of the last manual check / install

    /// "owner/repo", written into Info.plist by build.sh.
    let repo = Bundle.main.object(forInfoDictionaryKey: "DownloaderRepository") as? String
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private var lastCheck: Date?

    /// Checks at most every 6 hours unless `force` is set (menu command).
    func check(force: Bool = false) async {
        if !force, let last = lastCheck, Date().timeIntervalSince(last) < 6 * 3600 { return }
        lastCheck = Date()
        if force { message = nil }
        async let app: Void = checkApp()
        async let engine: Void = checkEngine()
        _ = await (app, engine)
        if force && appUpdate == nil && engineLatest == nil {
            message = "Everything is up to date."
        }
    }

    // MARK: App

    private func checkApp() async {
        guard let repo, let release = await latestRelease(repo) else { return }
        let tag = release.tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard Self.isNewer(tag, than: currentVersion),
              let asset = release.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
            appUpdate = nil
            return
        }
        appUpdate = AppRelease(version: tag, download: asset.url, page: release.page)
    }

    /// Downloads the release zip, swaps it in for the running app, and relaunches.
    func installAppUpdate() async {
        guard let update = appUpdate else { return }
        busy = "Downloading Downloader \(update.version)…"
        defer { busy = nil }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("DownloaderUpdate-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let (tmpZip, response) = try await URLSession.shared.download(from: update.download)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("download failed") }
            let zip = work.appendingPathComponent("update.zip")
            try fm.moveItem(at: tmpZip, to: zip)

            busy = "Installing…"
            guard await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]).code == 0 else { throw UpdateError("could not unzip") }
            let newApp = work.appendingPathComponent("Downloader.app")
            guard fm.fileExists(atPath: newApp.path) else { throw UpdateError("Downloader.app missing from the release") }
            _ = await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            let current = Bundle.main.bundleURL
            var trashed: NSURL?
            try fm.trashItem(at: current, resultingItemURL: &trashed)
            do {
                try fm.moveItem(at: newApp, to: current)
            } catch {
                if let t = trashed as URL? { try? fm.moveItem(at: t, to: current) } // put the old one back
                throw error
            }

            // Relaunch once this process has quit.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", current.path]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            message = "Update failed: \(error.localizedDescription). You can download it from GitHub instead."
        }
    }

    // MARK: Engine (yt-dlp via Homebrew)

    private func checkEngine() async {
        guard let yt = Tools.find("yt-dlp") else { return }
        let installed = await Self.run(yt, ["--version"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        engineVersion = installed.isEmpty ? nil : installed
        guard let latest = await latestRelease("yt-dlp/yt-dlp")?.tag, !installed.isEmpty else { return }
        engineLatest = Self.isNewer(latest, than: installed) ? latest : nil
    }

    var canUpdateEngine: Bool { Tools.find("brew") != nil || Tools.find("yt-dlp") != nil }

    func updateEngine() async {
        busy = "Updating yt-dlp and ffmpeg…"
        defer { busy = nil }
        let result: (code: Int32, output: String)
        if let brew = Tools.find("brew") {
            result = await Self.run(brew, ["upgrade", "yt-dlp", "ffmpeg"])
        } else if let yt = Tools.find("yt-dlp") {
            result = await Self.run(yt, ["-U"])
        } else {
            message = "yt-dlp isn't installed. Run: brew install yt-dlp ffmpeg"
            return
        }
        let target = engineLatest
        await checkEngine()
        if result.code != 0 {
            message = "Update failed: " + (result.output.split(separator: "\n").last.map(String.init) ?? "unknown error")
        } else if let target, engineLatest != nil {
            message = "Homebrew doesn't have yt-dlp \(target) yet — try again in a day."
        } else {
            message = "yt-dlp is up to date (\(engineVersion ?? "?"))."
        }
    }

    // MARK: Helpers

    private struct Release { let tag: String; let page: URL; let assets: [(name: String, url: URL)] }

    private func latestRelease(_ repo: String) async -> Release? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let assets = (json["assets"] as? [[String: Any]] ?? []).compactMap { a -> (String, URL)? in
            guard let n = a["name"] as? String, let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) else { return nil }
            return (n, u)
        }
        return Release(tag: tag, page: page, assets: assets)
    }

    /// Compares dotted versions numerically: "1.10.0" > "1.9.2", "2026.12.01" > "2026.11.30".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let pb = b.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) async -> (code: Int32, output: String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = Tools.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            let buffer = OutputBuffer()
            // Drain while running so a chatty tool (brew) can't fill the pipe and stall.
            pipe.fileHandleForReading.readabilityHandler = { buffer.append($0.availableData) }
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
                cont.resume(returning: (proc.terminationStatus, buffer.text))
            }
            do { try p.run() } catch { cont.resume(returning: (-1, error.localizedDescription)) }
        }
    }
}

final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(data: data, encoding: .utf8) ?? "" }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Thin banner under the header: shown only when something needs attention.
struct UpdateBanner: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let busy = updater.busy {
                row(dot: Palette.accent) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                }
            } else {
                if let u = updater.appUpdate {
                    row(dot: Palette.accent) {
                        Text("Downloader \(u.version) is available — you have \(updater.currentVersion).")
                        Spacer()
                        TextKey(label: "Release Notes") { NSWorkspace.shared.open(u.page) }
                        TextKey(label: "Update & Relaunch") { Task { await updater.installAppUpdate() } }
                    }
                }
                if let latest = updater.engineLatest {
                    row(dot: Palette.accent) {
                        Text("yt-dlp \(latest) is available — you have \(updater.engineVersion ?? "?"). Sites change often; updating keeps downloads working.")
                            .lineLimit(2)
                        Spacer()
                        TextKey(label: "Update yt-dlp") { Task { await updater.updateEngine() } }
                    }
                }
                if let m = updater.message {
                    row(dot: Palette.muted) {
                        Text(m)
                        Spacer()
                        Button { updater.message = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func row<C: View>(dot: Color, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Circle().fill(dot).frame(width: 6, height: 6)
            content()
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.hairline))
    }
}
