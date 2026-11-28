import AppKit
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = output.deletingLastPathComponent().appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels))
        image.lockFocus()
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let bounds = CGRect(x: 36, y: 36, width: 952, height: 952)
        let tile = CGPath(roundedRect: bounds, cornerWidth: 210, cornerHeight: 210, transform: nil)
        context.addPath(tile)
        context.clip()
        let colors = [NSColor(calibratedRed: 0.09, green: 0.25, blue: 0.24, alpha: 1).cgColor,
                      NSColor(calibratedRed: 0.035, green: 0.085, blue: 0.11, alpha: 1).cgColor] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0,1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 150, y: 1000), end: CGPoint(x: 900, y: 100), options: [])
        let drive = CGRect(x: 205, y: 196, width: 535, height: 620)
        let drivePath = CGPath(roundedRect: drive, cornerWidth: 82, cornerHeight: 82, transform: nil)
        context.setShadow(offset: CGSize(width: 0, height: -25), blur: 45, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        context.setFillColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.30, alpha: 1).cgColor)
        context.addPath(drivePath)
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0)
        context.setFillColor(NSColor.black.withAlphaComponent(0.10).cgColor)
        context.fill(CGRect(x: 205, y: 270, width: 535, height: 36))
        context.setFillColor(NSColor(calibratedRed: 0.16, green: 0.25, blue: 0.25, alpha: 1).cgColor)
        context.fillEllipse(in: CGRect(x: 645, y: 235, width: 20, height: 20))
        let photo = CGRect(x: 285, y: 390, width: 305, height: 260)
        context.setStrokeColor(NSColor(calibratedRed: 0.19, green: 0.28, blue: 0.25, alpha: 0.85).cgColor)
        context.setLineWidth(22)
        context.addPath(CGPath(roundedRect: photo, cornerWidth: 24, cornerHeight: 24, transform: nil))
        context.strokePath()
        context.setFillColor(NSColor(calibratedRed: 0.19, green: 0.28, blue: 0.25, alpha: 0.85).cgColor)
        context.fillEllipse(in: CGRect(x: 492, y: 550, width: 46, height: 46))
        context.move(to: CGPoint(x: 306, y: 414))
        context.addLine(to: CGPoint(x: 385, y: 530))
        context.addLine(to: CGPoint(x: 460, y: 447))
        context.addLine(to: CGPoint(x: 510, y: 487))
        context.addLine(to: CGPoint(x: 570, y: 413))
        context.closePath()
        context.fillPath()
        context.setFillColor(NSColor(calibratedRed: 0.46, green: 0.82, blue: 0.70, alpha: 1).cgColor)
        context.fillEllipse(in: CGRect(x: 604, y: 287, width: 267, height: 267))
        context.setStrokeColor(NSColor(calibratedRed: 0.055, green: 0.13, blue: 0.15, alpha: 1).cgColor)
        context.setLineWidth(27)
        context.setLineCap(.round)
        context.addArc(center: CGPoint(x: 737, y: 420), radius: 67, startAngle: .pi * 0.05, endAngle: .pi * 1.63, clockwise: false)
        context.strokePath()
        context.move(to: CGPoint(x: 748, y: 331))
        context.addLine(to: CGPoint(x: 762, y: 356))
        context.addLine(to: CGPoint(x: 735, y: 363))
        context.strokePath()
        image.unlockFocus()
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
try FileManager.default.removeItem(at: iconset)
