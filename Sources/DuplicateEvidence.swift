// SPDX-License-Identifier: GPL-2.0-or-later
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import zlib

struct DuplicateFrame {
    static let side = 32
    let pixels: [UInt8], hash: UInt64, cropHash: UInt64
    let detailed: Bool
    init?(_ data: [UInt8]) {
        let n = Self.side
        guard data.count == n * n * 4 else { return nil }
        pixels = data
        func luminance(_ x: Int, _ y: Int) -> Int {
            let i = 4 * (y * n + x)
            return (Int(data[i]) * 3 + Int(data[i + 1]) * 6 + Int(data[i + 2])) / 10
        }
        func gradient(_ inset: Int) -> UInt64 {
            var code: UInt64 = 0
            for y in 0..<8 {
                let row = inset + (2 * y + 1) * (n - 2 * inset) / 16
                for x in 0..<8 {
                    let col = inset + x * (n - 1 - 2 * inset) / 8
                    let next = inset + (x + 1) * (n - 1 - 2 * inset) / 8
                    code = (code << 1) | (luminance(next, row) > luminance(col, row) ? 1 : 0)
                }
            }
            return code
        }
        hash = gradient(0)
        cropHash = gradient(3)
        var sum = 0
        var square = 0
        for y in 0..<n {
            for x in 0..<n {
                let v = luminance(x, y)
                sum += v
                square += v * v
            }
        }
        detailed = square / (n * n) - (sum / (n * n)) * (sum / (n * n)) > 140
    }
    init?(_ image: CGImage) {
        let n = Self.side
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let ctx = CGContext(
                    data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        self.init(bytes)
    }
    /// Align normalized full frames first. A shifted or cropped match can only qualify for visual review.
    func distance(_ other: Self, crop: Int = 0, dx: Int = 0, dy: Int = 0) -> (mean: Double, worstTile: Double) {
        let n = Self.side
        var total = 0
        var worst = 0
        for by in stride(from: 0, to: n, by: 4) {
            for bx in stride(from: 0, to: n, by: 4) {
                var block = 0
                for y in by..<(by + 4) {
                    let sy = min(n - 1, max(0, crop + (2 * y + 1) * (n - 2 * crop) / (2 * n) + dy))
                    for x in bx..<(bx + 4) {
                        let sx = min(n - 1, max(0, crop + (2 * x + 1) * (n - 2 * crop) / (2 * n) + dx))
                        let a = 4 * (y * n + x)
                        let b = 4 * (sy * n + sx)
                        var rgb = 0
                        for k in 0..<3 { rgb += abs(Int(pixels[a + k]) - Int(other.pixels[b + k])) }
                        block += max(rgb / 3, abs(Int(pixels[a + 3]) - Int(other.pixels[b + 3])))
                    }
                }
                total += block
                worst = max(worst, block)
            }
        }
        return (Double(total) / Double(n * n), Double(worst) / 16)
    }
}

struct DuplicateEvidence {
    var width = 0, height = 0, frames = [DuplicateFrame]()
    var capture = "", multiImage = false
    var duration = 0.0, audioLayouts = [String](), hasOtherTracks = false
    var expectedFrames: Int?, pictureDuration: Double?
    var audioPrint: [Double]?
    var aspect: Double { Double(width) / Double(max(1, height)) }
}

enum DuplicateProbe {
    static let fractions = [0.04, 0.24, 0.5, 0.76, 0.96]
    static let ffmpeg = TransportPreview.decoderURL
    static let ffprobe = ffmpeg.map { $0.deletingLastPathComponent().appendingPathComponent("ffprobe") }.flatMap {
        FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil
    }
    private static func imageSource(_ item: RecoveredMedia) -> CGImageSource? {
        CGImageSourceCreateWithURL(item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
    static func photo(_ item: RecoveredMedia) -> DuplicateEvidence {
        var e = DuplicateEvidence()
        guard let source = imageSource(item), let properties = PhotoDecoder.properties(for: item) else { return e }
        let w = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        e.width = rotated ? h : w
        e.height = rotated ? w : h
        e.multiImage = CGImageSourceGetCount(source) != 1
        let exif = properties[kCGImagePropertyExifDictionary] as? [String: Any]
        if let time = exif?["DateTimeOriginal"] as? String {
            e.capture = time + (exif?["SubsecTimeOriginal"] as? String ?? "")
        }
        if let thumb = PhotoDecoder.thumbnail(for: item, maxPixelSize: 128), let frame = DuplicateFrame(thumb) {
            e.frames = [frame]
        }
        return e
    }
    // ImageIO can return a full-sized, partly blank raster from a truncated image.
    private static func hasImageEnd(_ item: RecoveredMedia) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: item.url) else { return false }
        defer { try? handle.close() }
        do {
            let magic = try handle.read(upToCount: 12) ?? Data()
            if magic.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
                try handle.seek(toOffset: 8)
                var offset: Int64 = 8
                var sawHeader = false
                var sawData = false
                while offset + 12 <= item.size {
                    try Task.checkCancellation()
                    guard let head = try handle.read(upToCount: 8), head.count == 8 else { return false }
                    let count = head.prefix(4).reduce(Int64(0)) { $0 * 256 + Int64($1) }
                    guard count <= item.size - offset - 12 else { return false }
                    let kind = head.suffix(4)
                    let name = String(decoding: kind, as: UTF8.self)
                    if !sawHeader {
                        guard name == "IHDR" && count == 13 else { return false }
                        sawHeader = true
                    }
                    if name == "IDAT" { sawData = true }
                    var crc = kind.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, 4) }
                    var left = count
                    while left > 0 {
                        try Task.checkCancellation()
                        guard let bytes = try handle.read(upToCount: Int(min(262144, left))), !bytes.isEmpty else {
                            return false
                        }
                        crc = bytes.withUnsafeBytes {
                            crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
                        }
                        left -= Int64(bytes.count)
                    }
                    guard let tail = try handle.read(upToCount: 4), tail.count == 4,
                        tail.reduce(UInt32(0), { $0 << 8 | UInt32($1) }) == UInt32(truncatingIfNeeded: crc)
                    else { return false }
                    if name == "IEND" { return sawData && count == 0 }
                    offset += count + 12
                }
                return false
            }
            if magic.starts(with: [255, 216]), item.size >= 4 {
                try handle.seek(toOffset: UInt64(max(0, item.size - 8192)))
                let tail = try handle.readToEnd() ?? Data()
                guard let end = tail.range(of: Data([255, 217]), options: .backwards) else { return false }
                return tail[end.upperBound...].allSatisfy { $0 == 0 || $0 == 255 }
            }
            if magic.starts(with: "GIF8".utf8), item.size > 0 {
                try handle.seek(toOffset: UInt64(item.size - 1))
                return try handle.read(upToCount: 1)?.first == 0x3b
            }
            if magic.starts(with: "RIFF".utf8), magic.count == 12, magic.suffix(4).elementsEqual("WEBP".utf8) {
                let len = magic[4..<8].reversed().reduce(Int64(0)) { $0 * 256 + Int64($1) }
                return len + 8 <= item.size
            }
            return true
        } catch { return false }
    }
    private static func photoComplete(_ item: RecoveredMedia) -> Bool {
        guard hasImageEnd(item), let source = imageSource(item), CGImageSourceGetStatus(source) == .statusComplete else {
            return false
        }
        let count = CGImageSourceGetCount(source)
        guard (1...128).contains(count) else { return false }
        for i in 0..<count {
            guard !Task.isCancelled, let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
                w > 0, h > 0, w <= 80_000_000 / h
            else { return false }
            let ok = autoreleasepool {
                CGImageSourceCreateImageAtIndex(source, i, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                    != nil
                    && CGImageSourceGetStatusAtIndex(source, i) == .statusComplete
            }
            if !ok { return false }
        }
        return true
    }

    // Fixed executable paths, local media demuxers, bounded binary output and cancellation for damaged files.
    private static func run(_ executable: URL?, _ args: [String], limit: Int, timeout: Double) throws -> Data {
        try Task.checkCancellation()
        guard let executable else { throw DuplicateError.unreadable }
        let p = Process()
        let pipe = Pipe()
        p.executableURL = executable
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardOutput = pipe
        p.qualityOfService = .utility
        try p.run()
        defer {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
        }
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw DuplicateError.unreadable }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var result = Data()
        var buf = [UInt8](repeating: 0, count: 32768)
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw DuplicateError.unreadable }
            let readCount = Darwin.read(fd, &buf, buf.count)
            if readCount > 0 {
                guard result.count + readCount <= limit else { throw DuplicateError.unreadable }
                result.append(contentsOf: buf.prefix(readCount))
            } else if readCount == 0 {
                break
            } else if errno == EAGAIN || errno == EINTR {
                usleep(8_000)
            } else {
                throw DuplicateError.unreadable
            }
        }
        while p.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw DuplicateError.unreadable }
            usleep(8_000)
        }
        guard p.terminationStatus == 0 else { throw DuplicateError.unreadable }
        return result
    }
    private static func input(_ item: RecoveredMedia) -> [String] {
        [
            "-protocol_whitelist", "file,pipe", "-format_whitelist",
            MediaIndex.videoDemuxers[item.url.pathExtension.lowercased()] ?? "", "-i", item.url.path,
        ]
    }
    private static let decode = ["-nostdin", "-v", "error", "-threads", "1", "-filter_threads", "1"]
    static func video(_ item: RecoveredMedia) throws -> DuplicateEvidence {
        var e = DuplicateEvidence()
        let fields =
            "format=duration:stream=codec_type,width,height,channels,channel_layout,sample_aspect_ratio,duration,nb_frames:stream_side_data=rotation:stream_disposition=attached_pic:stream_tags=language"
        let metadata = try run(
            ffprobe, ["-v", "error", "-show_entries", fields, "-of", "json"] + input(item), limit: 131072, timeout: 15)
        guard let json = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
            let streams = json["streams"] as? [[String: Any]], let fmt = json["format"] as? [String: Any],
            let duration = Double(fmt["duration"] as? String ?? ""), duration.isFinite, duration > 0, duration < 604800,
            let v = streams.first(where: { $0["codec_type"] as? String == "video" })
        else { return e }
        e.duration = duration
        e.expectedFrames = Int(v["nb_frames"] as? String ?? "")
        e.pictureDuration = Double(v["duration"] as? String ?? "")
        let w = v["width"] as? Int ?? 0
        let h = v["height"] as? Int ?? 0
        let rotation = ((v["side_data_list"] as? [[String: Any]])?.first?["rotation"] as? Int) ?? 0
        e.width = rotation % 180 == 0 ? w : h
        e.height = rotation % 180 == 0 ? h : w
        let audios = streams.filter { $0["codec_type"] as? String == "audio" }
        e.audioLayouts = audios.map { s in
            let tags = s["tags"] as? [String: String]
            return "\(s["channels"] as? Int ?? 0)/\(s["channel_layout"] as? String ?? "?")/\(tags?["language"] ?? "und")"
        }
        e.hasOtherTracks =
            streams.count != 1 + audios.count
            || !["1:1", "0:1", "N/A"].contains(v["sample_aspect_ratio"] as? String ?? "1:1")
        guard w > 0, h > 0, w <= 80_000_000 / h else { return e }
        for fraction in fractions {
            let t = max(0, min(duration * fraction, duration - 0.08))
            let args =
                decode + ["-ss", String(t)] + input(item) + [
                    "-map", "0:v:0", "-an", "-sn", "-frames:v", "1", "-vf", "scale=32:32:flags=area", "-pix_fmt", "rgba",
                    "-f", "rawvideo", "pipe:1",
                ]
            if let data = try? run(ffmpeg, args, limit: 4096, timeout: 18), let frame = DuplicateFrame(Array(data)) {
                e.frames.append(frame)
            }
            try Task.checkCancellation()
        }
        return e
    }
    /// Local spectral summaries of three separate PCM excerpts. Treat multitrack or uncertain audio as manual review.
    static func audio(_ item: RecoveredMedia, _ duration: Double) throws -> [Double] {
        var fingerprint = [Double]()
        let length = min(1.2, duration * 0.24)
        guard length >= 0.12 else { throw DuplicateError.unreadable }
        let frequencies = [90.0, 180, 300, 480, 760, 1200, 1800, 2800]
        let coefficients = frequencies.map { 2 * cos(2 * Double.pi * $0 / 8000) }
        for fraction in [0.15, 0.51, 0.84] {
            let t = max(0, min(duration * fraction - length / 2, duration - length))
            let args =
                decode + ["-ss", String(t)] + input(item) + [
                    "-map", "0:a:0", "-vn", "-t", String(length), "-ac", "1", "-ar", "8000", "-f", "s16le", "pipe:1",
                ]
            let bytes = [UInt8](try run(ffmpeg, args, limit: 24000, timeout: 16))
            guard bytes.count >= Int(length * 8000) * 2 / 2 else { throw DuplicateError.unreadable }
            let samples = stride(from: 0, to: bytes.count - 1, by: 2).map { i in
                Double(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) / 32768
            }
            for block in 0..<4 {
                let slice = samples[(block * samples.count / 4)..<((block + 1) * samples.count / 4)]
                var bands = [Double](repeating: 0, count: coefficients.count)
                var energy = 0.0
                for start in stride(from: slice.startIndex, to: slice.endIndex - 95, by: 96) {
                    let chunk = samples[start..<(start + 96)]
                    energy += chunk.reduce(0) { $0 + $1 * $1 }
                    for (index, c) in coefficients.enumerated() {
                        var a = 0.0
                        var b = 0.0
                        for sample in chunk {
                            let n = sample + c * a - b
                            b = a
                            a = n
                        }
                        bands[index] += max(0, a * a + b * b - c * a * b)
                    }
                }
                let total = max(0.00000001, bands.reduce(0, +))
                fingerprint += bands.map { sqrt($0 / total) }
                fingerprint.append(min(1, sqrt(energy / Double(max(1, slice.count))) * 3))
            }
        }
        return fingerprint
    }
    static func complete(_ file: DuplicateFile, _ e: DuplicateEvidence) -> Bool {
        guard !file.media.isBroken, file.media.isCurrentFile, !e.frames.isEmpty else { return false }
        if !file.media.isVideoFile {
            guard photoComplete(file.media) else { return false }
            let ext = file.media.url.pathExtension.lowercased()
            if ffmpeg != nil && ["jpg", "jpeg", "png"].contains(ext) {
                let args =
                    decode + [
                        "-xerror", "-err_detect", "explode", "-protocol_whitelist", "file,pipe",
                        "-f", "image2", "-pattern_type", "none", "-i", file.media.url.path,
                        "-frames:v", "1", "-f", "null", "-",
                    ]
                return (try? run(ffmpeg, args, limit: 0, timeout: 45)) != nil
            }
            return true
        }
        guard e.frames.count == fractions.count else { return false }
        let args =
            decode + ["-xerror", "-err_detect", "explode"] + input(file.media) + [
                "-map", "0:v", "-map", "0:a?", "-sn", "-dn", "-progress", "pipe:1", "-stats_period", "30", "-f", "null", "-",
            ]
        guard let data = try? run(ffmpeg, args, limit: 1_048_576, timeout: min(21600, max(30, e.duration * 2 + 30))) else {
            return false
        }
        let progress = String(decoding: data, as: UTF8.self).split(separator: "\n")
        if let expected = e.expectedFrames, expected > 0 {
            func counter(_ key: String) -> Int {
                progress.compactMap { line in
                    line.hasPrefix(key) ? Int(line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)) : nil
                }.max() ?? 0
            }
            guard counter("frame=") - counter("dup_frames=") >= expected else { return false }
        }
        if let pictureDuration = e.pictureDuration, pictureDuration.isFinite, pictureDuration > 0,
           pictureDuration + max(0.4,min(1.0,e.duration*0.005)) < e.duration { return false }
        let end = progress.compactMap { line -> Double? in
                guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return nil }
                return us / 1_000_000
            }.max() ?? 0
        return end > 0 && end + min(1, max(0.15, e.duration * 0.003)) >= e.duration
    }
}
