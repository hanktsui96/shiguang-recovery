// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Original 32-pixel artwork. Integral source pixels stay crisp on 1× and Retina displays.
enum ClassicGlyph: CaseIterable {
    case computer, drive, folder, photo, film, clock, diskette, magnifyIn, magnifyOut, fit, next, previous, pause, compare, refresh, star, tag, info, copy, gear, book

    private static let pictures = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.draw()) })
    var image: CGImage { Self.pictures[self]! }

    private func draw() -> CGImage {
        let g = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.translateBy(x: 0, y: 32); g.scaleBy(x: 1, y: -1); g.setShouldAntialias(false)
        let dark = 0x233044, gray = 0x85858a, light = 0xe3dfce, ivory = 0xfffae5
        let blue = 0x326eaf, sky = 0x81c9ef, green = 0x40833b, leaf = 0x8fc94e
        func ink(_ value: Int) {
            g.setFillColor(red: CGFloat(value >> 16 & 255)/255, green: CGFloat(value >> 8 & 255)/255,
                           blue: CGFloat(value & 255)/255, alpha: 1)
        }
        func box(_ x:Int,_ y:Int,_ w:Int,_ h:Int,_ color:Int){ink(color);g.fill(CGRect(x:x,y:y,width:w,height:h))}
        func poly(_ color:Int,_ points:(Int,Int)...) {
            ink(color);g.beginPath();g.move(to:CGPoint(x:points[0].0,y:points[0].1))
            for p in points.dropFirst(){g.addLine(to:CGPoint(x:p.0,y:p.1))};g.closePath();g.fillPath()
        }
        func oval(_ x:Int,_ y:Int,_ w:Int,_ h:Int,_ color:Int){ink(color);g.fillEllipse(in:CGRect(x:x,y:y,width:w,height:h))}
        func page(_ x:Int,_ y:Int,_ w:Int,_ h:Int) {
            box(x+1,y+1,w,h,dark);box(x,y,w,h,gray);box(x+1,y+1,w-2,h-2,0xfff9e7)
            box(x+2,y+2,w-4,1,0xffffff)
        }
        switch self {
        case .computer:
            poly(0x646471,(3,5),(7,2),(26,2),(29,5),(29,20),(25,23),(4,21))
            poly(0xb7b3a5,(3,5),(7,2),(26,2),(24,5))
            box(3,5,22,16,dark);box(4,5,20,14,light);box(5,6,18,12,0x77786e)
            box(6,7,16,10,0x16384d);box(7,8,14,8,0x157e9e)
            for n in 0..<6 {box(7,8+n,14-n,1,[0x5bc9c2,0x4cb7b9,0x37a6b3,0x2797ab,0x218caa,0x197fa1][n])}
            box(22,19,1,1,0x79b63c);box(10,21,9,2,gray)
            poly(0x6b6b6a,(1,24),(7,21),(25,21),(30,24),(30,28),(25,30),(2,28))
            box(2,24,23,4,light);box(3,24,21,1,ivory);box(10,26,9,1,dark);box(21,26,2,1,green)
            poly(gray,(7,29),(25,29),(30,31),(9,31));box(10,29,12,1,ivory)
        case .drive:
            poly(dark,(1,18),(8,8),(26,8),(30,17),(30,25),(26,28),(2,26))
            poly(0xd6d5c9,(2,18),(9,9),(25,9),(28,17),(24,20))
            box(3,19,22,6,0xb1aea2);box(4,20,20,1,ivory);box(5,22,11,1,gray);box(20,23,3,1,green)
            box(11,12,10,1,gray);box(10,14,10,1,gray)
        case .folder:
            poly(0x895626,(2,6),(11,6),(14,9),(28,9),(29,24),(26,27),(2,27))
            poly(0xe4a638,(3,7),(10,7),(13,10),(27,10),(27,24),(3,25))
            box(4,8,6,1,0xffedb0);box(5,12,19,11,0xfff5d6)
            poly(0x9a691b,(2,14),(29,12),(30,14),(27,26),(2,28))
            poly(0xf2be55,(3,15),(29,13),(26,25),(3,27))
            poly(0xffdd76,(4,16),(28,14),(27,18),(4,21));box(5,15,14,1,0xffed9a)
        case .photo:
            page(2,5,27,22);box(5,8,21,15,0x42668d);box(6,9,19,13,sky)
            oval(18,10,4,4,0xffdb58)
            poly(green,(6,19),(12,13),(17,17),(21,14),(25,17),(25,22),(6,22))
            poly(leaf,(6,21),(13,16),(18,19),(22,17),(25,18),(25,22),(6,22))
        case .film:
            box(2,3,27,26,dark);box(7,5,17,10,blue);box(7,17,17,10,0x6492b3)
            for n in stride(from:5,to:28,by:5){box(3,n,2,3,ivory);box(26,n,2,3,ivory)}
            poly(0xf5c34c,(10,7),(10,14),(18,10));poly(green,(7,25),(13,19),(19,23),(24,20),(24,26),(7,26))
        case .clock, .info:
            oval(4,4,25,25,dark);oval(4,3,24,24,gray);oval(6,5,20,20,self == .clock ? ivory : blue)
            if self == .clock {box(15,7,2,10,dark);box(15,15,8,2,blue);box(15,6,1,2,dark);box(7,14,2,1,dark)}
            else {box(14,8,4,3,0xffffff);box(13,13,5,8,0xffffff);box(12,21,8,2,0xffffff)}
        case .diskette:
            box(3,3,25,26,dark);box(4,4,22,23,0x446c99);box(8,4,14,9,0xc7d2cf);box(16,5,4,6,dark)
            box(7,17,16,10,ivory);box(9,20,12,1,gray);box(9,23,10,1,gray)
        case .magnifyIn, .magnifyOut, .compare:
            poly(dark,(2,25),(11,16),(15,20),(7,29),(3,29));poly(0xba612a,(3,25),(11,17),(13,19),(5,28))
            oval(10,2,19,19,dark);oval(11,3,17,16,0xa5b9c5);oval(13,5,13,12,blue);oval(14,6,11,10,sky)
            box(16,6,6,1,0xebfffa);box(15,10,9,2,0x244766)
            if self != .magnifyOut {box(19,7,2,8,0x244766)}
        case .fit:
            box(3,5,25,21,dark);box(4,6,23,18,sky);box(6,8,19,14,0xfff7da)
            box(8,10,5,2,blue);box(8,10,2,5,blue);box(18,18,5,2,blue);box(21,15,2,5,blue)
        case .previous, .next, .refresh:
            if self == .previous {g.translateBy(x:32,y:0);g.scaleBy(x:-1,y:1)}
            if self == .refresh {
                oval(4,6,23,21,green);oval(9,10,14,13,0xa6dfea);
                g.clear(CGRect(x:19,y:3,width:10,height:11))
                poly(green,(17,10),(27,4),(27,17));box(9,8,6,2,leaf)
            } else {
                poly(0x295a36,(2,11),(16,11),(16,4),(30,16),(16,29),(16,21),(2,21))
                poly(0x63a847,(4,12),(17,12),(17,7),(27,16),(17,25),(17,19),(4,19));box(5,13,11,2,0xb5db87)
            }
        case .pause:
            box(6,5,8,23,dark);box(18,5,8,23,dark);box(7,6,5,20,blue);box(19,6,5,20,blue);box(7,6,2,18,sky);box(19,6,2,18,sky)
        case .star:
            poly(0x97691a,(16,1),(21,10),(31,12),(23,20),(25,30),(16,25),(6,30),(8,19),(1,12),(12,10))
            poly(0xffc338,(16,4),(20,12),(27,13),(21,19),(22,26),(16,22),(9,26),(11,18),(5,13),(13,12))
            poly(0xffe897,(16,5),(16,16),(6,13),(13,12))
        case .tag:
            poly(0x79562c,(1,16),(16,2),(27,3),(30,13),(14,29))
            poly(0xead184,(3,16),(17,4),(26,5),(28,12),(14,26));oval(20,7,4,4,dark);box(9,18,8,1,0xa98843)
        case .copy, .book:
            if self == .book {box(2,4,27,24,blue);page(3,5,12,20);page(16,5,11,20);box(15,6,1,21,0xa4916a)}
            else {page(3,3,16,19);page(11,10,16,19)}
            for y in [12,15,18]{box(self == .book ? 5 : 14,y,self == .book ? 7 : 10,1,0x96a2a8)}
        case .gear:
            oval(7,7,18,18,dark)
            for i in [0,1,2,3] {g.saveGState();g.translateBy(x:16,y:16);g.rotate(by:CGFloat(i) * .pi / 4);box(-3,-13,6,26,gray);g.restoreGState()}
            oval(7,7,17,17,0x8da4af);oval(11,11,10,10,dark);oval(13,13,6,6,light)
        }
        return g.makeImage()!
    }
}

struct ClassicIcon: View {
    let kind: ClassicGlyph
    var size: CGFloat = 24
    var body: some View {
        Image(decorative: kind.image, scale: 1).resizable().interpolation(.none).antialiased(false)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct CRTTexture: View {
    @AppStorage("classicCRTTexture") private var enabled = true
    private static let tile: Image = {
        let g=CGContext(data:nil,width:3,height:4,bitsPerComponent:8,bytesPerRow:12,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.setFillColor(red:0.10,green:0.16,blue:0.30,alpha:0.030);g.fill(CGRect(x:0,y:0,width:3,height:1))
        g.setFillColor(red:0.18,green:0.30,blue:0.60,alpha:0.020);g.fill(CGRect(x:0,y:0,width:1,height:4))
        return Image(decorative:g.makeImage()!,scale:1).interpolation(.none)
    }()
    var body: some View {
        if enabled { Rectangle().fill(ImagePaint(image:Self.tile,scale:1)).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

extension View {
    func classicTexture() -> some View { overlay { CRTTexture() } }
    func classicToolbar() -> some View {
        background(LinearGradient(colors:[Color(red:0.92,green:0.94,blue:0.97),Color(red:0.78,green:0.83,blue:0.91)],startPoint:.top,endPoint:.bottom))
            .classicTexture().overlay(alignment:.top){Rectangle().fill(.white.opacity(0.85)).frame(height:1).allowsHitTesting(false)}
            .overlay(alignment:.bottom){Rectangle().fill(Color.gray.opacity(0.72)).frame(height:1).allowsHitTesting(false)}
    }
}

struct ClassicPhotoViewport: View {
    let image: NSImage
    let item: RecoveredMedia?
    let step: Int
    let originalLongSide: Int?
    let dragHelp: String
    let scaleChanged: (Int) -> Void
    @Environment(\.displayScale) private var displayScale
    @PhotoViewState private var pan = CGSize.zero

    var body: some View {
        GeometryReader { area in
            let source = image.size
            let fit = min(area.size.width / max(1, source.width), area.size.height / max(1, source.height))
            let factor = fit * pow(2, Double(step) / 2)
            let width = max(1, source.width * factor), height = max(1, source.height * factor)
            let original = CGFloat(originalLongSide ?? Int(max(source.width, source.height)))
            let percent = Int((100 * max(width, height) * displayScale / max(1, original)).rounded())
            let bounds = CGSize(width: max(0, (width - area.size.width) / 2), height: max(0, (height - area.size.height) / 2))
            let canPan = bounds.width > 0.5 || bounds.height > 0.5
            let position = clamped(pan, to: bounds)
            ZStack {
                Image(nsImage: image).resizable().frame(width: width, height: height)
                    .overlay {
                        if item != nil || canPan {
                            MediaFileHandle(file: { item }, toolTip: dragHelp, onPan: canPan ? { delta in
                                let current = clamped(pan, to: bounds)
                                pan = clamped(CGSize(width: current.width + delta.width, height: current.height + delta.height), to: bounds)
                            } : nil).accessibilityHidden(true)
                        }
                    }.offset(x: position.width, y: position.height)
            }.frame(width: area.size.width, height: area.size.height).clipped()
                .onChange(of: step) { _, value in if value <= 0 { pan = .zero } }
                .onChange(of: item?.id) { _, _ in pan = .zero }
                .onChange(of: percent, initial: true) { _, value in scaleChanged(value) }
        }
    }

    private func clamped(_ offset: CGSize, to bounds: CGSize) -> CGSize {
        CGSize(width: min(bounds.width, max(-bounds.width, offset.width)),
               height: min(bounds.height, max(-bounds.height, offset.height)))
    }
}

private typealias PhotoViewState<Value> = SwiftUI.State<Value>

// Menu tracking and keyboard navigation remain native. The visible face uses the same palette as the toolbar.
struct ClassicMenu<Face: View, Items: View>: View {
    let title: String
    @ViewBuilder var face: () -> Face
    @ViewBuilder var items: () -> Items
    var body: some View {
        Menu { items() } label: { face().contentShape(Rectangle()) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel(title)
    }
}
