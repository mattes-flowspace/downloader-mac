import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Tools

enum Tools {
    static let searchDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    static func find(_ name: String) -> String? {
        for dir in searchDirs {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchDirs + [env["PATH"] ?? ""]).joined(separator: ":")
        return env
    }
}

/// Splits a byte stream into lines (pipe chunks can end mid-line; ffmpeg/yt-dlp also use \r).
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    func feed(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let idx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            if let s = String(data: lineData, encoding: .utf8), !s.isEmpty { lines.append(s) }
        }
        return lines
    }
}

// MARK: - Options

enum Format: String, CaseIterable, Identifiable {
    case mp4 = "Video", mp3 = "Audio"
    var id: String { rawValue }
}

/// Target height. `source` keeps the original resolution.
enum Resolution: Int, CaseIterable, Identifiable, Comparable {
    case source = 0, p2160 = 2160, p1440 = 1440, p1080 = 1080, p720 = 720, p480 = 480, p360 = 360
    var id: Int { rawValue }
    var label: String { self == .source ? "Best" : "\(rawValue)p" }
    static func < (a: Resolution, b: Resolution) -> Bool { a.rawValue < b.rawValue }
}

enum Compression: String, CaseIterable, Identifiable {
    case none, high, balanced, small
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "Original"
        case .high: "High"
        case .balanced: "Balanced"
        case .small: "Small"
        }
    }
    var tag: String {
        switch self {
        case .none: ""
        case .high: "hq"
        case .balanced: "balanced"
        case .small: "small"
        }
    }
    func crf(hevc: Bool) -> Int {
        switch self {
        case .none, .high: hevc ? 22 : 20
        case .balanced: hevc ? 27 : 24
        case .small: hevc ? 31 : 28
        }
    }
    var audioBitrate: String {
        switch self {
        case .none, .high: "192k"
        case .balanced: "128k"
        case .small: "96k"
        }
    }
}

/// Settings captured when an item is added, so each queue item keeps its own choices.
struct JobSettings: Equatable {
    var format: Format = .mp4
    var resolutions: Set<Resolution> = [.source]
    var compression: Compression = .none
    var hevc = false
    var wholePlaylist = false

    var sortedResolutions: [Resolution] { resolutions.sorted(by: >) }

    var summary: String {
        if format == .mp3 { return "MP3" }
        var parts = ["MP4", sortedResolutions.map(\.label).joined(separator: " ")]
        if compression != .none { parts.append(compression.label + (hevc ? " H.265" : "")) }
        return parts.joined(separator: " · ")
    }

    /// Used to name the "already downloaded" list for channels/playlists.
    var archiveTag: String {
        if format == .mp3 { return "mp3" }
        let res = sortedResolutions.map { $0 == .source ? "best" : "\($0.rawValue)" }.joined(separator: "-")
        return ["mp4", res, compression.tag, hevc ? "hevc" : ""].filter { !$0.isEmpty }.joined(separator: "-")
    }
}

// MARK: - Queue item

@MainActor
final class QueueItem: ObservableObject, Identifiable {
    enum State { case waiting, running, done, failed, cancelled }

    let id = UUID()
    let input: String
    let localFile: URL?
    let settings: JobSettings
    let destination: URL

    @Published var title: String
    @Published var state: State = .waiting
    @Published var progress: Double = 0
    @Published var detail = "Waiting"
    @Published var log = ""
    @Published var outputFolder: URL
    /// Short reason shown instead of "Failed — see log".
    var failure: String?

    // Progress scoping: entries of a channel split 0…1, steps split each entry.
    private var entryLo = 0.0, entryHi = 1.0
    private var stepLo = 0.0, stepHi = 1.0

    init(input: String, localFile: URL?, settings: JobSettings, destination: URL) {
        self.input = input
        self.localFile = localFile
        self.settings = settings
        self.destination = destination
        self.outputFolder = destination
        self.title = localFile?.deletingPathExtension().lastPathComponent ?? input
    }

    var isCollection: Bool {
        localFile == nil && !URLKind.isInstagram(input) && (settings.wholePlaylist || URLKind.isCollection(input))
    }

    func setEntry(_ index: Int, of count: Int) {
        entryLo = Double(index) / Double(max(count, 1))
        entryHi = Double(index + 1) / Double(max(count, 1))
        setStep(0, 1)
    }
    func setStep(_ a: Double, _ b: Double) {
        let span = entryHi - entryLo
        stepLo = entryLo + span * a
        stepHi = entryLo + span * b
        progress = stepLo
    }
    func report(_ p: Double) { progress = stepLo + (stepHi - stepLo) * min(max(p, 0), 1) }
}

enum URLKind {
    /// Channel, playlist or set URLs that hold many items.
    static func isCollection(_ s: String) -> Bool {
        guard let u = URL(string: s), let host = u.host?.lowercased() else { return false }
        let path = u.path
        if host.contains("youtube.com") {
            if path.hasPrefix("/@") || path.hasPrefix("/channel/") || path.hasPrefix("/c/") || path.hasPrefix("/user/") { return true }
            if path == "/playlist" { return true }
        }
        if host.contains("soundcloud.com") && (path.contains("/sets/") || path.split(separator: "/").count == 1) { return true }
        if host.contains("mixcloud.com") && path.split(separator: "/").count == 1 { return true }
        return false
    }

    private static func instagramURL(_ s: String) -> URL? {
        guard let u = URL(string: s.contains("://") ? s : "https://" + s), let host = u.host?.lowercased(),
              ["instagram.com", "www.instagram.com", "m.instagram.com", "instagr.am", "www.instagr.am"].contains(host)
        else { return nil }
        return u
    }

    static func isInstagram(_ s: String) -> Bool { instagramURL(s) != nil }

    /// Single posts and Reels: /p/ID, /reel/ID, /reels/ID, /tv/ID (optionally after a user name) and /share/… links.
    static func isInstagramPost(_ s: String) -> Bool {
        guard let u = instagramURL(s) else { return false }
        return u.path.range(of: #"^/(share/.+|([^/]+/)?(p|tv|reels?)/(?!audio(/|$))[^/]+)"#, options: .regularExpression) != nil
    }

    /// Gives Instagram links one form, and points a bare YouTube channel URL
    /// (which lists tabs, not videos) at its Videos tab.
    static func normalize(_ s: String) -> String {
        if let u = instagramURL(s) { return "https://www.instagram.com" + u.path }
        guard let u = URL(string: s), let host = u.host?.lowercased(), host.contains("youtube.com") else { return s }
        let comps = u.path.split(separator: "/")
        let isChannelRoot = (comps.count == 1 && comps[0].hasPrefix("@"))
            || (comps.count == 2 && ["channel", "c", "user"].contains(String(comps[0])))
        return isChannelRoot ? s.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/videos" : s
    }
}

// MARK: - Queue engine

@MainActor
final class Queue: ObservableObject {
    // Settings for newly added items
    @Published var settings = JobSettings()
    @Published var folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!

    @Published var items: [QueueItem] = []
    @Published var isRunning = false
    @Published var paused = false
    @Published var selection: QueueItem.ID?

    private var current: QueueItem?
    private var process: Process?

    var ytDlp: String? { Tools.find("yt-dlp") }
    var ffmpeg: String? { Tools.find("ffmpeg") }
    var ffprobe: String? { Tools.find("ffprobe") }

    var missingTools: [String] {
        [("yt-dlp", ytDlp), ("ffmpeg", ffmpeg)].filter { $0.1 == nil }.map(\.0)
    }

    var selectedItem: QueueItem? {
        items.first { $0.id == selection } ?? current ?? items.last
    }

    // MARK: Adding

    /// Accepts text with one or more links and/or file paths.
    func add(text: String) {
        var inputs: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { continue }
            if localFile(l) != nil { inputs.append(l); continue }
            // Several URLs on one line, separated by spaces
            inputs += l.split(separator: " ").map(String.init).filter { $0.contains("://") || $0.contains(".") }
        }
        add(inputs: inputs)
    }

    func add(inputs: [String]) {
        for input in inputs {
            let file = localFile(input)
            let normalized = file == nil ? URLKind.normalize(input) : input
            items.append(QueueItem(input: normalized, localFile: file, settings: settings, destination: folder))
        }
        if !paused { startQueue() }
    }

    func addFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .video, .audio]
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(inputs: panel.urls.map(\.path)) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    private func localFile(_ line: String) -> URL? {
        var s = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if s.hasPrefix("file://"), let u = URL(string: s) { s = u.path }
        s = (s as NSString).expandingTildeInPath
        guard s.hasPrefix("/"), FileManager.default.fileExists(atPath: s) else { return nil }
        return URL(fileURLWithPath: s)
    }

    // MARK: Queue control

    func togglePause() {
        if paused || !isRunning {
            paused = false
            startQueue()
        } else {
            paused = true
            if let c = current { c.detail = "Paused"; process?.terminate() }
        }
    }

    func remove(_ item: QueueItem) {
        if item === current {
            item.state = .cancelled
            process?.terminate()
        }
        items.removeAll { $0 === item }
    }

    func retry(_ item: QueueItem) {
        item.state = .waiting
        item.progress = 0
        item.detail = "Waiting"
        if !paused { startQueue() }
    }

    func clearFinished() {
        items.removeAll { $0.state == .done || $0.state == .cancelled }
    }

    func reveal(_ item: QueueItem) { NSWorkspace.shared.open(item.outputFolder) }

    private func startQueue() {
        guard !isRunning else { return }
        isRunning = true
        Task {
            while !paused, let item = items.first(where: { $0.state == .waiting }) {
                current = item
                item.state = .running
                item.log = ""
                item.failure = nil
                let ok = await run(item)
                if item.state == .running {
                    if paused {
                        item.state = .waiting
                        item.detail = "Paused"
                    } else {
                        item.state = ok ? .done : .failed
                        item.progress = ok ? 1 : item.progress
                        if ok && !item.isCollection && item.detail != "Already downloaded" { item.detail = "Done" }
                        if !ok { item.detail = item.failure ?? "Failed — see log" }
                    }
                }
                current = nil
            }
            isRunning = false
        }
    }

    private func aborted(_ item: QueueItem) -> Bool { paused || item.state != .running }

    // MARK: Pipelines

    private typealias ToolPaths = (yt: String, ff: String, probe: String)

    private func run(_ item: QueueItem) async -> Bool {
        guard let ff = ffmpeg, let probe = ffprobe else {
            item.log += "ffmpeg not found — install with: brew install ffmpeg\n"
            return false
        }
        if let file = item.localFile {
            return await processLocal(file, item, (ytDlp ?? "", ff, probe))
        }
        guard let yt = ytDlp else {
            item.log += "yt-dlp not found — install with: brew install yt-dlp\n"
            return false
        }
        let tools = (yt, ff, probe)
        if URLKind.isInstagram(item.input) { return await processInstagram(item, tools) }
        return item.isCollection ? await processCollection(item, tools) : await processURL(item.input, into: item.destination, item, tools)
    }

    /// Channel / playlist: list entries, then download each one, skipping ones done before.
    private func processCollection(_ item: QueueItem, _ tools: ToolPaths) async -> Bool {
        item.detail = "Reading list…"
        var entries: [(id: String, url: String, title: String)] = []
        var listTitle = ""
        _ = await exec(tools.yt, ["--flat-playlist", "--yes-playlist", "--ignore-errors",
                                  "--print", "%(id)s\t%(url,webpage_url)s\t%(title)s\t%(playlist_title)s",
                                  item.input], item: item) { line in
            let f = line.components(separatedBy: "\t")
            guard f.count >= 4, f[1].contains("://") else { item.log += line + "\n"; return }
            entries.append((f[0], f[1], f[2] == "NA" ? "" : f[2]))
            if listTitle.isEmpty && f[3] != "NA" { listTitle = f[3] }
            item.detail = "Reading list… \(entries.count)"
        }
        if aborted(item) { return false }
        guard !entries.isEmpty else { item.log += "No videos found.\n"; return false }

        // e.g. "jawed - Videos" → "jawed"
        for suffix in [" - Videos", " - Shorts", " - Live"] where listTitle.hasSuffix(suffix) {
            listTitle = String(listTitle.dropLast(suffix.count))
        }
        if listTitle.isEmpty { listTitle = "Playlist" }
        let safe = listTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dir = item.destination.appendingPathComponent(safe)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        item.outputFolder = dir
        item.title = "\(listTitle) — \(entries.count) item\(entries.count == 1 ? "" : "s")"

        // List of finished entries, so re-adding a channel only fetches new videos.
        let archive = dir.appendingPathComponent(".downloader-\(item.settings.archiveTag).txt")
        var done = Set(((try? String(contentsOf: archive, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))

        var failures = 0, skipped = 0
        for (i, e) in entries.enumerated() {
            if aborted(item) { return false }
            item.setEntry(i, of: entries.count)
            let name = e.title.isEmpty ? e.url : e.title
            if done.contains(e.id) { skipped += 1; continue }
            item.detail = "Video \(i + 1) of \(entries.count) · \(name)"
            item.log += "— \(i + 1)/\(entries.count): \(name)\n"
            if await processURL(e.url, into: dir, item, tools) {
                done.insert(e.id)
                try? (done.sorted().joined(separator: "\n") + "\n").write(to: archive, atomically: true, encoding: .utf8)
            } else if !aborted(item) {
                failures += 1
            }
        }
        if aborted(item) { return false }
        var summary = "\(entries.count - failures - skipped) downloaded"
        if skipped > 0 { summary += " · \(skipped) already had" }
        if failures > 0 { summary += " · \(failures) failed" }
        item.detail = summary
        return failures == 0
    }

    /// One video/track URL.
    private func processURL(_ url: String, into dir: URL, _ item: QueueItem, _ tools: ToolPaths) async -> Bool {
        let s = item.settings
        let base = ["--newline", "--no-mtime", "--embed-metadata", "--no-playlist", "--ffmpeg-location", tools.ff]

        if s.format == .mp3 {
            if !item.isCollection { item.detail = "Downloading audio…" }
            item.setStep(0, 1)
            return await ytDlp(tools.yt, base + ["-P", dir.path, "-o", "%(title)s.%(ext)s",
                                                 "-x", "--audio-format", "mp3", "--audio-quality", "0",
                                                 "--embed-thumbnail", url], item)
        }

        if s.compression == .none {
            var ok = true
            let res = s.sortedResolutions
            for (i, r) in res.enumerated() {
                if aborted(item) { return false }
                item.setStep(Double(i) / Double(res.count), Double(i + 1) / Double(res.count))
                if !item.isCollection { item.detail = "Downloading \(r.label)…" }
                let cap = r == .source ? "" : "[height<=\(r.rawValue)]"
                let args = base + [
                    "-P", dir.path, "-o", "%(title)s [%(height)sp].%(ext)s",
                    "-f", "bv*\(cap)[vcodec^=avc1]+ba[ext=m4a]/bv*\(cap)[ext=mp4]+ba[ext=m4a]/bv*\(cap)+ba/b\(cap)/bv*+ba/b",
                    "--merge-output-format", "mp4", "--remux-video", "mp4", url,
                ]
                if !(await ytDlp(tools.yt, args, item)) { ok = false }
            }
            return ok
        }

        // Re-encode: download the best needed quality once, then encode each version.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Downloader-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let maxH = s.resolutions.contains(.source) ? nil : s.sortedResolutions.first?.rawValue
        let cap = maxH.map { "[height<=\($0)]" } ?? ""
        if !item.isCollection { item.detail = "Downloading source…" }
        item.setStep(0, 0.35)
        let args = base + ["-P", tmp.path, "-o", "%(title)s.%(ext)s",
                           "-f", "bv*\(cap)+ba/b\(cap)/bv*+ba/b", "--merge-output-format", "mkv", url]
        guard await ytDlp(tools.yt, args, item) else { return false }

        guard let file = mediaFiles(in: tmp).first else { item.log += "Downloaded file not found.\n"; return false }
        return await encodeVersions(of: file, into: dir, item, tools, stepFrom: 0.35)
    }

    /// An Instagram post or Reel. Differs from other sites: every post by one account has the
    /// same title (so the id goes into the file name), one post can hold several videos mixed
    /// with photos, and most videos are portrait (so "720p" means the short side).
    private func processInstagram(_ item: QueueItem, _ tools: ToolPaths) async -> Bool {
        let s = item.settings, url = item.input, dir = item.destination
        guard URLKind.isInstagramPost(url) else {
            item.log += "Profiles, stories and hashtags can't be downloaded. Open a single post or Reel on Instagram and paste its link.\n"
            item.failure = "Paste the link of a single post or Reel"
            return false
        }
        let base = ["--newline", "--no-mtime", "--embed-metadata", "--ffmpeg-location", tools.ff]
        let name = "%(title)s [%(id)s]"

        if s.format == .mp3 {
            item.detail = "Downloading audio…"
            item.setStep(0, 1)
            return await instagramFetch(tools.yt, base + ["-P", dir.path, "-o", name + ".%(ext)s",
                                                          "-f", "ba/b*[acodec!=?none]",
                                                          "-x", "--audio-format", "mp3", "--audio-quality", "0",
                                                          "--embed-thumbnail", url], item)
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Downloader-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        if s.compression == .none {
            // Some Reels have separate streams only as VP9, which QuickTime plays as sound without
            // a picture. Instagram's ready-made files (ids without "dash") are H.264, so use those then.
            var ok = true
            let res = s.sortedResolutions
            for (i, r) in res.enumerated() {
                if aborted(item) { return false }
                item.setStep(Double(i) / Double(res.count), Double(i + 1) / Double(res.count))
                item.detail = "Downloading \(r.label)…"
                let part = tmp.appendingPathComponent("\(i)")
                let args = base + ["-P", part.path, "-o", name + ".%(ext)s",
                                   "-f", "bv*[vcodec^=avc1]+ba/bv*[vcodec^=avc1]/bv*[format_id!^=dash]/bv*+ba/b",
                                   "-S", r == .source ? "res" : "res:\(r.rawValue)",
                                   "--merge-output-format", "mp4", "--remux-video", "mp4", url]
                if !(await instagramFetch(tools.yt, args, item)) { ok = false }
                for file in mediaFiles(in: part) {
                    if aborted(item) { return false }
                    if !(await savePlayable(file, max: r, into: dir, item, tools)) { ok = false }
                }
            }
            return ok
        }

        // Always the best source: posts are small, and in-between sizes (472p) would miss the chosen one.
        item.detail = "Downloading source…"
        item.setStep(0, 0.35)
        let args = base + ["-P", tmp.path, "-o", name + ".%(ext)s", "-f", "bv*+ba/b",
                           "-S", "res", "--merge-output-format", "mkv", url]
        var ok = await instagramFetch(tools.yt, args, item)
        if aborted(item) { return false }
        let media = mediaFiles(in: tmp)
        if media.isEmpty { return false }
        for (i, file) in media.enumerated() {
            if aborted(item) { return false }
            let span = 0.65 / Double(media.count)
            if !(await encodeVersions(of: file, into: dir, item, tools, stepFrom: 0.35 + span * Double(i),
                                      stepTo: 0.35 + span * Double(i + 1), shortSide: true)) { ok = false }
        }
        return ok
    }

    /// Saves a video as `Title [WxH].mp4`: as it is when it's H.264/H.265 and small enough, else converted to H.264.
    private func savePlayable(_ file: URL, max r: Resolution, into dir: URL, _ item: QueueItem, _ tools: ToolPaths) async -> Bool {
        let info = await probe(file, tools.probe, item)
        guard var w = info.width, var h = info.height else { item.log += "No video stream in \(file.lastPathComponent)\n"; return false }
        let title = file.deletingPathExtension().lastPathComponent
        let tooBig = r != .source && min(w, h) > r.rawValue
        if tooBig {
            let factor = Double(r.rawValue) / Double(min(w, h))
            (w, h) = (Int((Double(w) * factor / 2).rounded()) * 2, Int((Double(h) * factor / 2).rounded()) * 2)
        }
        let out = dir.appendingPathComponent("\(title) [\(w)x\(h)].mp4")
        if !tooBig && ["h264", "hevc"].contains(info.codec) {
            do {
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.moveItem(at: file, to: out)
            } catch { item.log += "Could not save \(out.lastPathComponent): \(error.localizedDescription)\n"; return false }
        } else {
            item.detail = "Converting to H.264…"
            let args = ["-i", file.path, "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "0", "-vf", "scale=\(w & ~1):\(h & ~1)",
                        "-c:v", "libx264", "-preset", "medium", "-crf", "\(Compression.high.crf(hevc: false))", "-pix_fmt", "yuv420p",
                        "-c:a", "aac", "-b:a", Compression.high.audioBitrate, "-movflags", "+faststart", out.path]
            guard await ffmpeg(tools.ff, args, duration: info.duration, item) else {
                try? FileManager.default.removeItem(at: out)
                return false
            }
        }
        item.log += "✓ \(out.lastPathComponent)\n"
        return true
    }

    /// Runs yt-dlp for a post. Photos (and silent videos, for MP3) inside a post with several
    /// items are reported as errors by yt-dlp, but don't count as a failure if a video was saved.
    private func instagramFetch(_ yt: String, _ args: [String], _ item: QueueItem) async -> Bool {
        let before = item.log.count
        let ok = await ytDlp(yt, args, item)
        let lines = item.log.dropFirst(before).split(separator: "\n")
        let got = lines.contains { $0.hasPrefix("[download] Destination: ") || $0.contains("has already been downloaded") }
        let errors = lines.filter { $0.hasPrefix("ERROR:") }
        let isPhoto = { (l: Substring) in l.contains("No video formats found") || l.contains("There is no video in this post") }
        let isSilent = { (l: Substring) in l.contains("Requested format is not available") }
        if ok && got { return true }
        if got && !errors.isEmpty && errors.allSatisfy({ isPhoto($0) || isSilent($0) }) { return true }

        if errors.contains(where: { $0.range(of: "log in|login|logged-in|registered users|restricted video|rate-limit|empty media response",
                                             options: [.regularExpression, .caseInsensitive]) != nil }) {
            item.failure = "Not public, or Instagram is blocking — try later"
            item.log += "Only public posts can be downloaded. If you can open this one without logging in, Instagram is limiting downloads — wait a while and retry.\n"
        } else if !got && errors.contains(where: isSilent) {
            item.failure = "This video has no sound"
        } else if !got && (errors.isEmpty && ok || errors.contains(where: isPhoto)) {
            item.failure = "No video in this post"
        }
        return false
    }

    private func mediaFiles(in dir: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { !["part", "ytdl", "json", "jpg", "webp", "png"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func processLocal(_ file: URL, _ item: QueueItem, _ tools: ToolPaths) async -> Bool {
        if item.settings.format == .mp3 {
            item.detail = "Converting to MP3…"
            let out = item.destination.appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".mp3")
            let info = await probe(file, tools.probe, item)
            return await ffmpeg(tools.ff, ["-i", file.path, "-vn", "-c:a", "libmp3lame", "-q:a", "0", out.path],
                                duration: info.duration, item)
        }
        return await encodeVersions(of: file, into: item.destination, item, tools, stepFrom: 0)
    }

    /// Encodes one file into every selected resolution with the item's compression.
    /// `shortSide`: measure portrait videos by width, so 720×1280 counts as 720p.
    private func encodeVersions(of file: URL, into dir: URL, _ item: QueueItem, _ tools: ToolPaths,
                                stepFrom: Double, stepTo: Double = 1, shortSide: Bool = false) async -> Bool {
        let s = item.settings
        let info = await probe(file, tools.probe, item)
        guard let height = info.height else { item.log += "No video stream in \(file.lastPathComponent)\n"; return false }
        let portrait = shortSide && (info.width ?? height) < height
        let srcH = portrait ? info.width! : height
        let title = file.deletingPathExtension().lastPathComponent
        let comp: Compression = s.compression == .none ? .high : s.compression

        var heights: [Int] = []
        for r in s.sortedResolutions {
            if r != .source && r.rawValue > srcH {
                item.log += "Skipped \(r.label): source is only \(srcH)p\n"
                continue
            }
            let h = r == .source ? srcH : r.rawValue
            if !heights.contains(h) { heights.append(h) }
        }
        if heights.isEmpty {
            item.log += "All chosen resolutions are larger than the source — using the source size (\(srcH)p).\n"
            heights = [srcH]
        }

        var ok = true
        for (i, h) in heights.enumerated() {
            if aborted(item) { return false }
            let span = (stepTo - stepFrom) / Double(max(heights.count, 1))
            item.setStep(stepFrom + span * Double(i), stepFrom + span * Double(i + 1))
            var tag = "\(h)p-\(comp.tag)"
            if s.hevc { tag += "-hevc" }
            let out = dir.appendingPathComponent("\(title) [\(tag)].mp4")
            if !item.isCollection { item.detail = "Encoding \(h)p · \(comp.label)\(s.hevc ? " · H.265" : "")…" }

            var args = ["-i", file.path, "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "0"]
            if h != srcH { args += ["-vf", portrait ? "scale=\(h):-2" : "scale=-2:\(h)"] }
            args += s.hevc ? ["-c:v", "libx265", "-tag:v", "hvc1", "-x265-params", "log-level=error"] : ["-c:v", "libx264"]
            args += ["-preset", "medium", "-crf", "\(comp.crf(hevc: s.hevc))", "-pix_fmt", "yuv420p",
                     "-c:a", "aac", "-b:a", comp.audioBitrate, "-movflags", "+faststart", out.path]

            if await ffmpeg(tools.ff, args, duration: info.duration, item) {
                item.log += "✓ \(out.lastPathComponent)\n"
            } else {
                ok = false
                try? FileManager.default.removeItem(at: out)
            }
        }
        return ok
    }

    // MARK: Tool wrappers

    private static let percentRegex = try! NSRegularExpression(pattern: #"\[download\]\s+([\d.]+)%"#)

    private func ytDlp(_ yt: String, _ args: [String], _ item: QueueItem) async -> Bool {
        await exec(yt, args, item: item) { line in
            let ns = line as NSString
            if let m = Self.percentRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
               let pct = Double(ns.substring(with: m.range(at: 1))) {
                item.report(pct / 100)
                return
            }
            item.log += line + "\n"
            if !item.isCollection, line.hasPrefix("[download] Destination: ") {
                var name = URL(fileURLWithPath: String(line.dropFirst(24))).deletingPathExtension().lastPathComponent
                if let r = name.range(of: #"\.f(\d+|dash-\w+)$"#, options: .regularExpression) { name.removeSubrange(r) }
                if let r = name.range(of: #" \[\d+p\]$"#, options: .regularExpression) { name.removeSubrange(r) }
                item.title = name
            }
            if line.contains("has already been downloaded") && !item.isCollection { item.detail = "Already downloaded" }
            if line.hasPrefix("[ExtractAudio]") && !item.isCollection { item.detail = "Converting to MP3…" }
            if (line.hasPrefix("[Merger]") || line.hasPrefix("[VideoRemuxer]")) && !item.isCollection { item.detail = "Merging…" }
        } == 0
    }

    private func ffmpeg(_ ff: String, _ args: [String], duration: Double?, _ item: QueueItem) async -> Bool {
        let full = ["-hide_banner", "-loglevel", "error", "-y", "-nostats", "-progress", "pipe:1"] + args
        return await exec(ff, full, item: item) { line in
            if line.hasPrefix("out_time_us=") {
                if let d = duration, d > 0, let us = Double(line.dropFirst(12)) { item.report(us / 1_000_000 / d) }
                return
            }
            if line.contains("=") && !line.contains(" ") { return } // other -progress keys
            item.log += line + "\n"
        } == 0
    }

    private func probe(_ file: URL, _ ffprobe: String, _ item: QueueItem) async -> (codec: String, width: Int?, height: Int?, duration: Double?) {
        var out: [String] = []
        _ = await exec(ffprobe, ["-v", "error", "-select_streams", "v:0",
                                 "-show_entries", "stream=codec_name,width,height:format=duration",
                                 "-of", "default=nw=1", file.path], item: item) { out.append($0) }
        var codec = "", w: Int?, h: Int?, d: Double?
        for l in out {
            if l.hasPrefix("codec_name="), codec.isEmpty { codec = String(l.dropFirst(11)) }
            if l.hasPrefix("width="), w == nil { w = Int(l.dropFirst(6)) }
            if l.hasPrefix("height="), h == nil { h = Int(l.dropFirst(7)) }
            if l.hasPrefix("duration=") { d = Double(l.dropFirst(9)) }
        }
        return (codec, w, h, d)
    }

    /// Runs a tool, delivering each output line on the main actor. Returns the exit code.
    private func exec(_ exe: String, _ args: [String], item: QueueItem,
                      onLine: @escaping @MainActor (String) -> Void) async -> Int32 {
        if aborted(item) { return -1 }
        return await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = Tools.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            let splitter = LineSplitter()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let data = h.availableData
                guard !data.isEmpty else { return }
                let lines = splitter.feed(data)
                Task { @MainActor in lines.forEach(onLine) }
            }
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = splitter.feed(pipe.fileHandleForReading.readDataToEndOfFile() + Data([0x0A]))
                let code = proc.terminationStatus
                Task { @MainActor in
                    rest.forEach(onLine)
                    cont.resume(returning: code)
                }
            }
            do {
                try p.run()
                process = p
            } catch {
                item.log += "Could not start \(exe): \(error.localizedDescription)\n"
                cont.resume(returning: -1)
            }
        }
    }
}

// MARK: - Design language (Braun / Dieter Rams)

enum Palette {
    static let body      = Color(red: 0.925, green: 0.918, blue: 0.898)   // warm light grey housing
    static let panel     = Color(red: 0.980, green: 0.976, blue: 0.965)   // off-white face plate
    static let ink       = Color(red: 0.165, green: 0.160, blue: 0.155)   // near-black type
    static let muted     = Color(red: 0.540, green: 0.525, blue: 0.505)   // labels
    static let hairline  = Color(red: 0.840, green: 0.830, blue: 0.810)
    static let well      = Color(red: 0.890, green: 0.882, blue: 0.862)   // recessed controls
    static let accent    = Color(red: 0.882, green: 0.345, blue: 0.118)   // Braun orange
    static let positive  = Color(red: 0.420, green: 0.560, blue: 0.330)   // quiet green
}

/// Small spaced capital label — the "printed on the device" look.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(Palette.muted)
    }
}

/// Segmented switch: recessed well with a raised white key for the active option.
struct Switch<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Text(label)
                    .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Palette.ink : Palette.muted)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Palette.panel)
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { selection = value } }
            }
        }
        .padding(2)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Toggle key for multi-select; selected keys get an orange indicator dot.
struct Key: View {
    let label: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(on ? Palette.accent : Palette.hairline).frame(width: 5, height: 5)
                Text(label).font(.system(size: 11.5, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? Palette.ink : Palette.muted)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(on ? Palette.panel : Palette.well, in: RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 1)
        }
        .buttonStyle(.plain)
    }
}

/// Round push button, like a Braun power key.
struct RoundButton: View {
    let symbol: String
    var size: CGFloat = 34
    var filled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(filled ? .white : Palette.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? Palette.accent : Palette.panel))
                .overlay(Circle().stroke(filled ? .clear : Palette.hairline))
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
        }
        .buttonStyle(.plain)
    }
}

struct TextKey: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.hairline))
        }
        .buttonStyle(.plain)
    }
}

struct Plate<Content: View>: View {
    var fill = false
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.hairline))
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var q = Queue()
    @ObservedObject var updater: Updater
    @State private var input = ""
    @State private var dropTargeted = false
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            UpdateBanner(updater: updater)
            inputPlate
            settingsPlate
            queuePlate
            if showLog { logPlate }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .frame(minWidth: 680, minHeight: 800)
        .background(Palette.body)
        .foregroundStyle(Palette.ink)
        .preferredColorScheme(.light)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in q.add(inputs: [url.path]) } }
                }
            }
            return true
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Downloader").font(.system(size: 20, weight: .semibold)).tracking(-0.3)
            Circle().fill(Palette.accent).frame(width: 6, height: 6).offset(y: -2)
            Spacer()
            if !q.missingTools.isEmpty {
                Text("Missing: \(q.missingTools.joined(separator: ", ")) — brew install yt-dlp ffmpeg")
                    .font(.system(size: 11)).foregroundStyle(Palette.accent)
            } else {
                Text(versionLine)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .tracking(0.6)
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(.top, 22) // clear the traffic lights
    }

    private var versionLine: String {
        var parts = ["v\(updater.currentVersion)"]
        if let e = updater.engineVersion { parts.append("yt-dlp \(e)") }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Input

    private var inputPlate: some View {
        Plate {
            VStack(alignment: .leading, spacing: 10) {
                Caption("Add to queue")
                HStack(spacing: 10) {
                    TextField("Video, Reel, playlist or channel link — or drop files", text: $input)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(dropTargeted ? Palette.accent : .clear, lineWidth: 1.5))
                        .onSubmit(submit)
                    RoundButton(symbol: "plus", action: submit)
                        .keyboardShortcut(.return, modifiers: [])
                        .help("Add to queue (↩)")
                }
                HStack(spacing: 8) {
                    TextKey(label: "Paste") {
                        if let s = NSPasteboard.general.string(forType: .string) { q.add(text: s) }
                    }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    TextKey(label: "Add Files…") { q.addFiles() }
                    Spacer()
                    Text("Channels & playlists are saved in their own folder and resume where they left off.")
                        .font(.system(size: 10.5)).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        q.add(text: text)
        input = ""
    }

    // MARK: Settings

    private var settingsPlate: some View {
        Plate {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Caption("Format")
                    HStack(spacing: 14) {
                        Switch(options: Format.allCases.map { ($0, $0 == .mp4 ? "MP4 Video" : "MP3 Audio") },
                               selection: $q.settings.format)
                        Spacer()
                        Toggle(isOn: $q.settings.wholePlaylist) {
                            Text("Whole playlist").font(.system(size: 11.5))
                        }
                        .toggleStyle(.switch).controlSize(.mini).tint(Palette.accent)
                        .help("For a video link that is part of a playlist, download the full playlist. Channel links always download everything.")
                    }
                }
                if q.settings.format == .mp4 {
                    GridRow {
                        Caption("Resolution")
                        HStack(spacing: 4) {
                            ForEach(Resolution.allCases) { r in
                                Key(label: r.label, on: q.settings.resolutions.contains(r)) { toggle(r) }
                            }
                        }
                    }
                    GridRow {
                        Caption("Compression")
                        HStack(spacing: 14) {
                            Switch(options: Compression.allCases.map { ($0, $0.label) }, selection: $q.settings.compression)
                            if q.settings.compression != .none {
                                Switch(options: [(false, "H.264"), (true, "H.265")], selection: $q.settings.hevc)
                                    .help("H.265: smaller files, slower to encode.")
                            }
                        }
                    }
                }
                GridRow {
                    Caption("Save to")
                    HStack(spacing: 8) {
                        Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Palette.muted)
                        Text(q.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        TextKey(label: "Change…") { q.chooseFolder() }
                        TextKey(label: "Open") { NSWorkspace.shared.open(q.folder) }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text(hint).font(.system(size: 10.5)).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func toggle(_ r: Resolution) {
        if q.settings.resolutions.contains(r) {
            if q.settings.resolutions.count > 1 { q.settings.resolutions.remove(r) }
        } else {
            q.settings.resolutions.insert(r)
        }
    }

    private var hint: String {
        let s = q.settings
        if s.format == .mp3 { return "Saved as “Title.mp3”, highest quality, with cover art." }
        let first = s.sortedResolutions.first.map { $0 == .source ? "1080p" : $0.label } ?? "720p"
        if s.compression == .none { return "Each resolution is downloaded as-is → “Title [\(first)].mp4”." }
        let tag = s.compression.tag + (s.hevc ? "-hevc" : "")
        return "Downloaded once, re-encoded per resolution → “Title [\(first)-\(tag)].mp4”. Works on local files."
    }

    // MARK: Queue

    private var queuePlate: some View {
        Plate(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Caption("Queue")
                    if !q.items.isEmpty {
                        Text("\(q.items.filter { $0.state == .done }.count)/\(q.items.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    TextKey(label: showLog ? "Hide Log" : "Log") { withAnimation { showLog.toggle() } }
                    TextKey(label: "Clear Finished") { q.clearFinished() }
                        .disabled(!q.items.contains { $0.state == .done || $0.state == .cancelled })
                    RoundButton(symbol: q.isRunning && !q.paused ? "pause.fill" : "play.fill",
                                size: 28, filled: !(q.isRunning && !q.paused)) { q.togglePause() }
                        .help(q.isRunning && !q.paused ? "Pause queue" : "Start queue")
                        .disabled(!q.isRunning && !q.items.contains { $0.state == .waiting })
                        .opacity(!q.isRunning && !q.items.contains { $0.state == .waiting } ? 0.4 : 1)
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
                if q.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 22, weight: .light)).foregroundStyle(Palette.hairline)
                        Text("Nothing queued").font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(q.items) { item in
                                QueueRow(item: item, selected: q.selection == item.id, queue: q)
                                    .onTapGesture { q.selection = item.id }
                                if item.id != q.items.last?.id {
                                    Rectangle().fill(Palette.hairline.opacity(0.6)).frame(height: 1)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(minHeight: showLog ? 140 : 200)
        .layoutPriority(-1)
    }

    // MARK: Log

    private var logPlate: some View {
        Plate {
            VStack(alignment: .leading, spacing: 8) {
                Caption("Log" + (q.selectedItem.map { " — " + $0.title } ?? ""))
                Group {
                    if let item = q.selectedItem {
                        LogView(item: item)
                    } else {
                        Text("No item selected").font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                }
                .frame(height: 96)
            }
        }
    }
}

struct LogView: View {
    @ObservedObject var item: QueueItem
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(item.log.isEmpty ? " " : item.log)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.ink.opacity(0.85))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("end")
            }
            .onChange(of: item.log) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

struct StatusLamp: View {
    let state: QueueItem.State
    var body: some View {
        ZStack {
            switch state {
            case .waiting:
                Circle().stroke(Palette.hairline, lineWidth: 1.5)
            case .running:
                Circle().fill(Palette.accent)
                Circle().fill(.white).frame(width: 4, height: 4)
            case .done:
                Circle().fill(Palette.ink)
                Image(systemName: "checkmark").font(.system(size: 6.5, weight: .heavy)).foregroundStyle(.white)
            case .failed:
                Circle().stroke(Palette.accent, lineWidth: 1.5)
                Text("!").font(.system(size: 8, weight: .heavy)).foregroundStyle(Palette.accent)
            case .cancelled:
                Circle().stroke(Palette.muted, lineWidth: 1.5)
            }
        }
        .frame(width: 13, height: 13)
    }
}

struct QueueRow: View {
    @ObservedObject var item: QueueItem
    let selected: Bool
    let queue: Queue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                StatusLamp(state: item.state)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if item.isCollection {
                            Image(systemName: "square.stack").font(.system(size: 10)).foregroundStyle(Palette.muted)
                        } else if item.localFile != nil {
                            Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(Palette.muted)
                        }
                        Text(item.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    }
                    HStack(spacing: 6) {
                        Text(item.settings.summary)
                            .font(.system(size: 10, weight: .semibold)).tracking(0.4)
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Palette.well, in: RoundedRectangle(cornerRadius: 3))
                        Text(item.detail).font(.system(size: 10.5)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if item.state == .running {
                    Text("\(Int(item.progress * 100))%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
                if item.state == .failed || item.state == .cancelled {
                    iconButton("arrow.clockwise", "Retry") { queue.retry(item) }
                }
                if item.state == .done || item.isCollection && item.state != .waiting {
                    iconButton("folder", "Show in Finder") { queue.reveal(item) }
                }
                iconButton("xmark", item.state == .running ? "Cancel" : "Remove") { queue.remove(item) }
            }
            if item.state == .running {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.well)
                        Capsule().fill(Palette.accent).frame(width: max(3, g.size.width * item.progress))
                    }
                }
                .frame(height: 3)
                .padding(.leading, 25)
                .animation(.linear(duration: 0.2), value: item.progress)
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 6)
        .background(selected ? Palette.well.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Palette.muted)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Palette.well))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

@main
struct DownloaderApp: App {
    @StateObject private var updater = Updater()

    var body: some Scene {
        WindowGroup("Downloader") {
            ContentView(updater: updater)
                .task { await updater.check() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await updater.check() } // re-checks at most every 6 hours
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 760, height: 840)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await updater.check(force: true) } }
                Button("Update yt-dlp") { Task { await updater.updateEngine() } }
            }
        }
    }
}
