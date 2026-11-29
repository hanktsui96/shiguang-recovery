// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import ImageIO

@main enum VisionChecks {
    static func media(_ url: URL, _ kind: MediaKind) throws -> RecoveredMedia {
        let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return RecoveredMedia(url: url, size: Int64(v.fileSize!), modified: v.contentModificationDate!, kind: kind, isThumbnail: false, isBroken: false)
    }
    static func main() async throws {
        let args = CommandLine.arguments
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let movie = args.count > 4 ? args[4] : "sample.mp4"
        let client = LocalVisionClient(port: args[2])!
        precondition(LocalVisionClient(port: "https://example.com") == nil && LocalVisionClient(port: "65536") == nil)
        let names = try await client.models()
        guard names.contains(args[3]) else { throw RecoveryError("Vision model unavailable") }
        let fixture = args[3] == "fixture-vision"
        if fixture { precondition(names == ["fixture-vision"]) }
        for (name,kind) in [("sample.jpg", MediaKind.photo), (movie, .video)] {
            let item = try media(folder.appendingPathComponent(name), kind)
            let bytes = try Data(contentsOf: item.url)
            let jpeg = try await VisionFrames.jpeg(for: item)
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw RecoveryError("Missing visual input") }
            precondition(kind == .video ? image.width == 1152 && image.height == 384 : max(image.width, image.height) <= 896)
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any]
            let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            precondition(props?[kCGImagePropertyGPSDictionary] == nil && exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
            let tags = try await client.classify(item, model: args[3], language: "zh-Hant")
            precondition((1...6).contains(tags.count))
            if fixture { precondition(tags == ["山", "圓形"]) }
            let after = try Data(contentsOf: item.url)
            precondition(item.isCurrentFile && after == bytes)
            print("PASS: \(name) \(image.width)×\(image.height), tags", tags); fflush(stdout)
        }
        if fixture {
            let photo = try media(folder.appendingPathComponent("sample.jpg"), .photo)
            for name in ["fixture-text","remote-alias","example:cloud"] {
                do { _ = try await client.classify(photo, model: name, language: "en"); throw RecoveryError("Accepted a non-local or text-only model") }
                catch VisionError.noVision {}
            }
        }
    }
}
