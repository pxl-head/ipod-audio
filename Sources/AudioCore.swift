import Darwin
import Foundation

enum AudioFormat: String, CaseIterable, Sendable {
    case alac, aac, mp3
    var suffix: String { self == .mp3 ? "mp3" : "m4a" }
}

struct Options: Sendable {
    var format: AudioFormat
    var bitrate: Int
    var cover: Bool
    var skipExisting: Bool
}

struct Track: Hashable, Sendable {
    let url: URL
    let relativeFolders: [String]
}

enum Sources {
    static let outputFolder = "iPod Audio"
    static let extensions: Set<String> = ["flac", "wav", "wave", "aiff", "aif", "aifc", "alac", "m4a", "mp4", "aac", "mp3", "ogg", "oga", "opus", "wma", "ape", "wv", "caf", "mka", "webm"]
    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

    static func gather(_ items: [URL]) -> (tracks: [Track], ignored: [String]) {
        var tracks: [Track] = []
        var seen = Set<String>()
        var ignored: [String] = []
        for item in items where item.isFileURL {
            let url = item.standardizedFileURL
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else {
                ignored.append(url.lastPathComponent); continue
            }
            if info.isDirectory == true {
                guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { failed, _ in
                    ignored.append(failed.lastPathComponent)
                    return true
                }) else { ignored.append(url.lastPathComponent); continue }
                var folderTracks: [Track] = []
                for case let file as URL in files {
                    guard let data = try? file.resourceValues(forKeys: keys), data.isSymbolicLink != true else { continue }
                    if data.isDirectory == true && file.lastPathComponent == outputFolder { files.skipDescendants(); continue }
                    guard data.isRegularFile == true, extensions.contains(file.pathExtension.lowercased()), seen.insert(file.standardizedFileURL.path).inserted else { continue }
                    let parent = file.deletingLastPathComponent()
                    let relative = parent.pathComponents.dropFirst(url.pathComponents.count)
                    folderTracks.append(Track(url: file.standardizedFileURL, relativeFolders: [url.lastPathComponent] + relative))
                }
                tracks.append(contentsOf: folderTracks.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending })
            } else if info.isRegularFile == true && extensions.contains(url.pathExtension.lowercased()) {
                if seen.insert(url.path).inserted { tracks.append(Track(url: url, relativeFolders: [])) }
            } else {
                ignored.append(url.lastPathComponent)
            }
        }
        return (tracks, ignored)
    }
}

struct Toolchain: Sendable {
    let ffmpeg: URL
    let ffprobe: URL

    static func locate() throws -> Self {
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"] + path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for directory in candidates {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            let ffmpeg = url.appendingPathComponent("ffmpeg"), ffprobe = url.appendingPathComponent("ffprobe")
            if fm.isExecutableFile(atPath: ffmpeg.path), fm.isExecutableFile(atPath: ffprobe.path) { return Self(ffmpeg: ffmpeg, ffprobe: ffprobe) }
        }
        throw ConversionIssue("Не найдены FFmpeg и ffprobe. Если установлен Homebrew, выполни: brew install ffmpeg.")
    }
}

struct ConversionIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class StopToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var active: Process?
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() {
        lock.withLock {
            cancelled = true
            if let active, active.isRunning { active.terminate() }
        }
    }
    func check() throws { if isCancelled { throw CancellationError() } }
    func start(_ process: Process) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
            active = process
        }
    }
    func finish() { lock.withLock { active = nil } }
    func commit(_ action: () throws -> URL?) throws -> URL? {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            return try action()
        }
    }
}

struct Converter: Sendable {
    let tools: Toolchain
    private let inputs = ["-protocol_whitelist", "file", "-format_whitelist", "flac,wav,aiff,mov,mp4,m4a,3gp,3g2,mj2,aac,mp3,ogg,asf,ape,wv,caf,matroska,webm"]
    private struct Probe: Decodable {
        struct Stream: Decodable {
            let index: Int
            let codec_type: String?
            let codec_name: String?
            let disposition: [String: Int]?
        }
        let streams: [Stream]
    }

    // A nil result means a deliberate skip, not a failed conversion.
    func convert(_ track: Track, to output: URL?, options: Options, stop: StopToken) throws -> URL? {
        try stop.check()
        let fm = FileManager.default
        let parent = track.url.deletingLastPathComponent()
        let directory = output.map { root in
            track.relativeFolders.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        } ?? parent.appendingPathComponent(Sources.outputFolder, isDirectory: true)
        let stem = track.url.deletingPathExtension().lastPathComponent
        func candidate(_ number: Int) -> URL {
            let suffix = number == 1 ? "" : " (\(number))"
            // Allow room for extension and collision suffix on filesystems with a 255-byte limit.
            let budget = 245 - suffix.utf8.count
            let name = stem.unicodeScalars.reduce(into: "") { result, scalar in
                if result.utf8.count + scalar.utf8.count <= budget && result.utf8.count < budget {
                    result.unicodeScalars.append(scalar)
                }
            }
            return directory.appendingPathComponent(name + suffix).appendingPathExtension(options.format.suffix)
        }
        if options.skipExisting && fm.fileExists(atPath: candidate(1).path) { return nil }

        let data = try run(tools.ffprobe, ["-v", "error"] + inputs + ["-show_entries", "stream=index,codec_name,codec_type:stream_disposition=attached_pic,default", "-of", "json", track.url.path], captureOutput: true, stop: stop)
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else { throw ConversionIssue("Не удалось прочитать структуру аудиофайла.") }
        let audioStreams = probe.streams.filter { $0.codec_type == "audio" }
        guard let stream = audioStreams.first(where: { $0.disposition?["default"] == 1 }) ?? audioStreams.first else {
            throw ConversionIssue("В файле нет звуковой дорожки.")
        }
        let picture = options.cover ? probe.streams.first {
            $0.codec_type == "video" && $0.disposition?["attached_pic"] == 1 && ["mjpeg", "png"].contains($0.codec_name ?? "")
        } : nil
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".ipod-audio-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        let partial = temporary.appendingPathComponent("audio").appendingPathExtension(options.format.suffix)
        var args = ["-hide_banner", "-nostdin", "-v", "error", "-xerror"] + inputs + ["-i", track.url.path, "-map", "0:\(stream.index)", "-map_metadata", "0", "-map_metadata", "0:s:\(stream.index)", "-map_chapters", "-1", "-ar", "44100", "-ac", "2"]
        switch options.format {
        case .alac:
            args += ["-af", "aresample=osr=44100:osf=s16p:dither_method=triangular", "-sample_fmt", "s16p", "-c:a", "alac"]
        case .aac:
            args += ["-c:a", "aac", "-profile:a", "aac_low", "-b:a", "\(options.bitrate)k"]
        case .mp3:
            args += ["-c:a", "libmp3lame", "-b:a", "\(options.bitrate)k", "-id3v2_version", "3"]
        }
        if let picture {
            args += ["-map", "0:\(picture.index)", "-c:v", "copy", "-disposition:v", "attached_pic", "-metadata:s:v", "comment=Cover (front)"]
        }
        if options.format != .mp3 { args += ["-movflags", "+faststart", "-f", "ipod"] }
        _ = try run(tools.ffmpeg, args + [partial.path], captureOutput: false, stop: stop)
        let attributes = try fm.attributesOfItem(atPath: partial.path)
        guard (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw ConversionIssue("Кодировщик вернул пустой файл.") }

        return try stop.commit {
            for number in 1...10_000 {
                let target = candidate(number)
                if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
                let code = errno
                if code == EEXIST { if options.skipExisting { return nil }; continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            throw ConversionIssue("Не удалось подобрать свободное имя файла.")
        }
    }

    private func run(_ executable: URL, _ args: [String], captureOutput: Bool, stop: StopToken) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = executable; process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "FFREPORT"); env["LC_ALL"] = "C"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = captureOutput ? pipe : FileHandle.nullDevice
        process.standardError = captureOutput ? FileHandle.nullDevice : pipe
        try stop.start(process)
        defer { stop.finish() }
        var data = Data()
        // Drain the pipe while the child runs, but bound memory even if the file is broken.
        let limit = captureOutput ? 1_048_576 : 16_384
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
        }
        process.waitUntilExit()
        try stop.check()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let details = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConversionIssue(details.isEmpty ? "Не удалось обработать аудио (\(executable.lastPathComponent), код \(process.terminationStatus))." : details)
        }
        return data
    }
}
