import Foundation
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else { fatalError("Usage: swift Tests/MakeFixtures.swift <synthetic-output-directory>") }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let width = 640, height = 480
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.setFillColor(CGColor(red: 0.12, green: 0.37, blue: 0.40, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
context.setFillColor(CGColor(red: 0.99, green: 0.76, blue: 0.30, alpha: 1))
context.fillEllipse(in: CGRect(x: 380, y: 260, width: 140, height: 140))
context.setFillColor(CGColor(red: 0.42, green: 0.8, blue: 0.67, alpha: 1))
context.move(to: CGPoint(x: 0, y: 0))
context.addLine(to: CGPoint(x: 250, y: 330))
context.addLine(to: CGPoint(x: 490, y: 0))
context.closePath()
context.fillPath()
let image = context.makeImage()!
for (ext, type) in [("jpg", UTType.jpeg), ("png", UTType.png), ("heic", UTType.heic)] {
    let url = folder.appendingPathComponent("sample.\(ext)")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { fatalError("Failed creating \(ext)") }
}

let videoURL = folder.appendingPathComponent("sample.mp4")
if FileManager.default.fileExists(atPath: videoURL.path) { try FileManager.default.removeItem(at: videoURL) }
let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
let recorded = AVMutableMetadataItem()
recorded.identifier = .quickTimeMetadataCreationDate
recorded.value = "2015-12-31T23:30:00-08:00" as NSString
recorded.dataType = kCMMetadataBaseDataType_UTF8 as String
writer.metadata = [recorded]
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240, kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
for frame in 0..<30 {
    while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
    CVPixelBufferLockBaseAddress(buffer!, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 240))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: frame * 8, y: 12, width: 15, height: 15))
    CVPixelBufferUnlockBaseAddress(buffer!, [])
    guard adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(frame), timescale: 15)) else { fatalError("Append failed") }
}
input.markAsFinished()
let semaphore = DispatchSemaphore(value: 0)
writer.finishWriting { semaphore.signal() }
semaphore.wait()
guard writer.status == .completed else { fatalError(writer.error!.localizedDescription) }

let raw = folder.appendingPathComponent("fixture.img")
FileManager.default.createFile(atPath: raw.path, contents: nil)
let file = try FileHandle(forWritingTo: raw)
try file.truncate(atOffset: 32 * 1024 * 1024)
for (i, ext) in ["jpg", "png", "heic", "mp4"].enumerated() {
    try file.seek(toOffset: UInt64((i + 1) * 4 * 1024 * 1024))
    try file.write(contentsOf: Data(contentsOf: folder.appendingPathComponent("sample.\(ext)")))
}
try file.close()
print("Created JPEG, PNG, HEIC, MP4 and a sector-aligned raw image: \(folder.path)")
