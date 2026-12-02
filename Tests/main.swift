import Foundation

let fm = FileManager.default
func check(_ condition: @autoclosure () -> Bool, _ why: String) throws {
    if !condition() { throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
}
func run(_ tool: URL, _ args: [String]) throws -> Data {
    let proc = Process(), out = Pipe()
    proc.executableURL = tool; proc.arguments = args; proc.standardOutput = out
    try proc.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    try check(proc.terminationStatus == 0, "Command failed: \(args)")
    return data
}
func main() throws {
    let fm = FileManager.default
    let tools = try Toolchain.locate()
    let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IPOD_TEST_TMP"]!, isDirectory: true)
    let root = base.appendingPathComponent("IPodAudioTests-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let input = root.appendingPathComponent("Альбом/CD 1", isDirectory: true)
    try fm.createDirectory(at: input, withIntermediateDirectories: true)
    let cd = input.appendingPathComponent("01 — Трек.flac")
    let hi = input.appendingPathComponent("02 — Hi-res.flac")
    let cover = root.appendingPathComponent("cover.png")
    _ = try run(tools.ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "color=red:s=64x64", "-frames:v", "1", "-update", "1", "-threads:v", "1", cover.path])
    _ = try run(tools.ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=d=0.35", "-i", cover.path, "-map", "0:a", "-map", "1:v", "-c:a", "flac", "-c:v", "copy", "-ac", "2", "-disposition:v", "attached_pic", "-metadata", "title=Тест", "-metadata", "artist=Исполнитель", "-metadata", "album=Альбом", "-metadata", "track=1/9", cd.path])
    _ = try run(tools.ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=d=0.35:r=96000", "-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24", hi.path])
    let before = try Data(contentsOf: cd)
    func probe(_ file: URL) throws -> ([String: Any], [[String: Any]]) {
        let data = try run(tools.ffprobe, ["-v", "error", "-show_streams", "-show_format", "-of", "json", file.path])
        let report = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let tags = (report["format"] as? [String: Any])?["tags"] as? [String: Any] ?? [:]
        return (tags, report["streams"] as! [[String: Any]])
    }
    func pcm(_ file: URL) throws -> Data {
        try run(tools.ffmpeg, ["-v", "error", "-i", file.path, "-map", "0:a:0", "-f", "s16le", "-"])
    }
    let engine = Converter(tools: tools)
    let output = root.appendingPathComponent("Выход", isDirectory: true)
    let standard = Options(format: .alac, bitrate: 192, cover: true, skipExisting: false)
    let gathered = Sources.gather([root.appendingPathComponent("Альбом"), cd]).tracks
    try check(gathered.map(\.url.lastPathComponent) == [cd.lastPathComponent, hi.lastPathComponent], "Recursive folder selection and overlap deduplication")
    let first = try engine.convert(gathered[0], to: output, options: standard, stop: StopToken())!
    try check(first.path == output.appendingPathComponent("Альбом/CD 1/01 — Трек.m4a").path, "Preserve album folders")
    let (tags, streams) = try probe(first), audio = streams[0]
    try check(audio["codec_name"] as? String == "alac" && audio["sample_rate"] as? String == "44100" && audio["channels"] as? Int == 2 && audio["bits_per_raw_sample"] as? String == "16", "ALAC CD contract")
    let identical = try pcm(cd) == pcm(first)
    try check(identical, "CD-quality decoded PCM is bit-identical")
    let unchanged = try Data(contentsOf: cd) == before
    try check(unchanged, "Original FLAC intact")
    try check(tags["title"] as? String == "Тест" && tags["artist"] as? String == "Исполнитель" && tags["album"] as? String == "Альбом" && tags["track"] as? String == "1/9", "Music metadata preserved")
    try check(streams.count == 2 && (streams[1]["disposition"] as? [String: Int])?["attached_pic"] == 1, "Embedded cover preserved")
    print("PASS ALAC: bit-exact CD PCM, Cyrillic tags, cover, folder structure and untouched original")

    let second = try engine.convert(gathered[1], to: output, options: standard, stop: StopToken())!
    let hiAudio = try probe(second).1[0]
    try check(hiAudio["sample_rate"] as? String == "44100" && hiAudio["bits_per_raw_sample"] as? String == "16" && hiAudio["channels"] as? Int == 2, "24-bit/96 kHz mono converted to 16-bit/44.1 kHz stereo")
    let again = try engine.convert(gathered[0], to: output, options: standard, stop: StopToken())!
    try check(again.lastPathComponent == "01 — Трек (2).m4a", "Naming collision uses suffix")
    var skip = standard; skip.skipExisting = true
    let skipped = try engine.convert(gathered[0], to: output, options: skip, stop: StopToken())
    try check(skipped == nil, "Existing files can be skipped")
    print("PASS hi-res conversion, no overwrite, collision and skip")

    for format in [AudioFormat.aac, .mp3] {
        let result = try engine.convert(gathered[0], to: nil, options: Options(format: format, bitrate: 192, cover: false, skipExisting: false), stop: StopToken())!
        try check(result.deletingLastPathComponent().path == input.appendingPathComponent("iPod Audio").path, "Default output next to source")
        let (_, streams) = try probe(result)
        try check(streams.count == 1 && streams[0]["codec_name"] as? String == format.rawValue && streams[0]["sample_rate"] as? String == "44100" && streams[0]["channels"] as? Int == 2, "\(format) compatible stream without cover")
        if format == .aac { try check(streams[0]["profile"] as? String == "LC", "AAC LC") }
    }
    let readd = Sources.gather([root.appendingPathComponent("Альбом")]).tracks
    try check(readd.count == 2, "Adding the album again ignores generated iPod Audio subfolder")
    print("PASS AAC-LC/MP3, cover switch and skip generated directories during rescan")

    let opus = input.appendingPathComponent("03 — Opus.opus")
    _ = try run(tools.ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=d=0.35", "-c:a", "libopus", "-metadata", "title=Opus Track", opus.path])
    let opusOut = try engine.convert(Track(url: opus, relativeFolders: []), to: output, options: standard, stop: StopToken())!
    let opusTags = try probe(opusOut).0
    try check(opusTags["title"] as? String == "Opus Track", "Preserve track-level Opus metadata")
    print("PASS Opus: track metadata survives conversion")

    let broken = input.appendingPathComponent("broken.flac")
    try Data("not audio".utf8).write(to: broken)
    do {
        _ = try engine.convert(Track(url: broken, relativeFolders: []), to: output, options: standard, stop: StopToken())
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Broken input succeeded"])
    } catch is ConversionIssue {}
    let stop = StopToken(); stop.cancel()
    do {
        _ = try engine.convert(gathered[0], to: output, options: standard, stop: stop)
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cancelled conversion succeeded"])
    } catch is CancellationError {}
    let files = fm.enumerator(atPath: output.path)?.allObjects as? [String] ?? []
    try check(files.allSatisfy { !$0.contains(".ipod-audio-") && !$0.contains("broken") }, "Failure and cancellation leave no partial output")
    print("PASS malformed input, cancellation and cleanup")
}

do { try main() } catch { FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8)); exit(1) }
