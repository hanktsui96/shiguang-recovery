import SwiftUI
import AppKit

private enum SummerArt {
    static func load(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Opening").flatMap(NSImage.init(contentsOf:))
    }
    static let entrance = load("entrance"), room = load("room"), wallpaper = load("wallpaper")
    static let soda = load("soda"), lane = load("lane")
}

private struct Still: View {
    let picture: NSImage?
    var body: some View {
        if let picture { Image(nsImage: picture).resizable().interpolation(.high) }
        else { Color(white: 0.15) }
    }
}

struct OpeningView: View {
    let language: InterfaceLanguage
    let finish: () -> Void
    @StateObject private var story = OpeningStory()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func t(_ key: String) -> String { I18n.text(key, language: language) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch story.stage {
            case .doorway, .room, .booting:
                FamilyRoom(story: story, t: t)
            case .reveal:
                reunion
            default:
                SummerDesktop(story: story, language: language, finish: finish)
                    .environment(\.layoutDirection, language.isRTL ? .rightToLeft : .leftToRight)
            }
            if story.stage != .reveal {
                Button(action: finish) {
                    Image(systemName: "forward.end.fill").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white).frame(width: 38, height: 32)
                        .background(.black.opacity(0.52), in: Capsule())
                }.buttonStyle(.plain).padding(18).help(t("summer_skip")).accessibilityLabel(t("summer_skip"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: story.stage)
        .onExitCommand { story.back() }
        .task(id: story.stage) {
            switch story.stage {
            case .booting:
                do { try await Task.sleep(nanoseconds: reduceMotion ? 150_000_000 : 950_000_000) }
                catch { return }
                story.finishBoot()
            case .searching:
                guard let resources = Bundle.main.resourceURL else { story.searchFailed(); return }
                let task = Task.detached(priority: .userInitiated) { try OpeningDisk.recover(in: resources) }
                do {
                    let data = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                    try Task.checkCancellation()
                    story.receive(data)
                } catch { if !Task.isCancelled { story.searchFailed() } }
            default: break
            }
        }
    }

    private var reunion: some View {
        GeometryReader { geometry in
            ZStack {
                Still(picture: SummerArt.room).scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
                LinearGradient(colors: [.black.opacity(0.86), .black.opacity(0.53)], startPoint: .leading, endPoint: .trailing)
                HStack(spacing: 42) {
                    VStack(alignment: .leading, spacing: 18) {
                        DriveLogo().frame(width: 46, height: 46)
                        Text("拾光恢復").font(.custom("Songti TC", size: 46).weight(.bold))
                        Text(t("summer_description")).font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
                        Button(action: finish) { Label(t("summer_workspace"), systemImage: "externaldrive.fill").padding(.horizontal, 6) }
                            .buttonStyle(XPButtonStyle()).keyboardShortcut(.defaultAction).padding(.top, 8)
                    }.foregroundStyle(.white).frame(maxWidth: 330, alignment: .leading)
                    VStack(spacing: 12) {
                        Still(picture: story.recoveredImage).aspectRatio(4/3, contentMode: .fit)
                        Text(t("summer_height")).font(.custom(language.fontName, size: 17)).foregroundStyle(.black)
                    }.padding(14).background(Color(white: 0.97)).rotationEffect(.degrees(2))
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 5).frame(width: min(geometry.size.width * 0.39, 475))
                }.padding(40)
            }
        }
    }
}

private struct SceneGeometry {
    let width: CGFloat, height: CGFloat, left: CGFloat, top: CGFloat
    init(_ size: CGSize, picture: NSImage?, focus: CGPoint) {
        let art = picture?.size ?? CGSize(width: 16, height: 9)
        let scale = max(size.width / max(1, art.width), size.height / max(1, art.height))
        width = art.width * scale
        height = art.height * scale
        left = -max(0, width - size.width) * focus.x
        top = -max(0, height - size.height) * focus.y
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: left + x * width, y: top + y * height) }
}

private struct FamilyRoom: View {
    @ObservedObject var story: OpeningStory
    let t: (String) -> String
    var body: some View {
        GeometryReader { geometry in
            let outdoors = story.stage == .doorway
            let picture = outdoors ? SummerArt.entrance : SummerArt.room
            let scene = SceneGeometry(geometry.size, picture: picture, focus: CGPoint(x: 0.5, y: 0.52))
            ZStack(alignment: .topLeading) {
                Still(picture: picture).frame(width: scene.width, height: scene.height)
                    .position(scene.point(0.5, 0.5)).accessibilityHidden(true)
                if outdoors {
                    hotspot("door.left.hand.open", title: t("summer_enter"), action: story.enterRoom)
                        .frame(width: scene.width * 0.25, height: scene.height * 0.52)
                        .position(scene.point(0.54, 0.54))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("summer_city")).font(.system(size: 17, weight: .semibold))
                        Text("2002.08.18").font(.system(size: 13, weight: .medium, design: .monospaced))
                    }.foregroundStyle(.white).shadow(color: .black, radius: 3)
                        .padding(28).frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                } else if story.stage == .room {
                    hotspot("power", title: t("summer_power"), marker: CGSize(width: scene.width * 0.078, height: scene.height * 0.15), action: story.powerOn)
                        .frame(width: scene.width * 0.25, height: scene.height * 0.39)
                        .position(scene.point(0.712, 0.38))
                } else {
                    Path { p in
                        p.move(to: scene.point(0.623, 0.249)); p.addLine(to: scene.point(0.794, 0.244))
                        p.addLine(to: scene.point(0.792, 0.482)); p.addLine(to: scene.point(0.621, 0.475)); p.closeSubpath()
                    }.fill(LinearGradient(colors: [.cyan.opacity(0.47), xpBlue.opacity(0.68)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: .cyan.opacity(0.6), radius: 8)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading).clipped()
        }
    }

    private func hotspot(_ icon: String, title: String, marker: CGSize = .zero, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Color.clear
                Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 47, height: 47).background(.black.opacity(0.52), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1.5)).shadow(radius: 4)
                    .offset(marker)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title).keyboardShortcut(.defaultAction)
    }
}

private struct SummerDesktop: View {
    @ObservedObject var story: OpeningStory
    let language: InterfaceLanguage
    let finish: () -> Void
    private func t(_ key: String) -> String { I18n.text(key, language: language) }
    private var title: String {
        if let photo = story.preview { return photo.filename }
        switch story.stage {
        case .disk, .searching, .candidate, .failed: return t("summer_floppy") + " (A:)"
        case .foundPhoto: return SummerPhoto.height.filename
        default: return t("summer_album")
        }
    }
    private func picture(_ photo: SummerPhoto) -> NSImage? {
        switch photo { case .soda: return SummerArt.soda; case .lane: return SummerArt.lane; case .height: return story.recoveredImage }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Still(picture: SummerArt.wallpaper).scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
                VStack(spacing: 0) {
                    ZStack {
                        if story.stage == .desktop {
                            Button(action: story.openAlbum) {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Image(systemName: "folder.fill").font(.system(size: 56)).foregroundStyle(xpGold)
                                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 23, weight: .bold))
                                            .foregroundStyle(.white).offset(x: 3, y: 5)
                                    }.shadow(color: .black.opacity(0.4), radius: 1, y: 2)
                                    Text(t("summer_album")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                        .shadow(color: .black, radius: 2, y: 1)
                                }.padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(t("summer_album")).keyboardShortcut(.defaultAction)
                                .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            window
                                .frame(width: min(790, geometry.size.width - 110), height: min(526, geometry.size.height - 125))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    taskbar
                }
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }.foregroundStyle(xpInk)
    }

    private var taskbar: some View {
        HStack(spacing: 7) {
            Button { story.startMenuOpen.toggle() } label: {
                Label(t("summer_start"), systemImage: "square.grid.2x2.fill")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 17)
                    .frame(height: 38).background(LinearGradient(colors: [Color(red: 0.45, green: 0.74, blue: 0.36), xpGreen, Color(red: 0.18, green: 0.43, blue: 0.16)], startPoint: .top, endPoint: .bottom))
            }.buttonStyle(.plain)
                .popover(isPresented: $story.startMenuOpen, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 12) {
                        Button { story.startMenuOpen = false; story.openAlbum() } label: { Label(t("summer_album"), systemImage: "folder.fill") }
                            .disabled(story.stage != .desktop)
                        Button { story.startMenuOpen = false; finish() } label: { Label(t("summer_skip"), systemImage: "forward.end.fill") }
                    }.buttonStyle(.plain).foregroundStyle(xpInk).padding(12)
                        .background(xpCream).xpWindowBorder().presentationBackground(xpCream)
                }
            if story.stage != .desktop {
                Label(title, systemImage: "folder.fill").lineLimit(1).font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.white.opacity(0.19), in: RoundedRectangle(cornerRadius: 3))
            }
            Spacer()
            Text("16:18").font(.system(size: 13, design: .monospaced)).padding(.horizontal, 15)
        }.foregroundStyle(.white)
            .background(LinearGradient(colors: [.blue, xpBlue], startPoint: .top, endPoint: .bottom))
    }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(xpGold)
                Text(title).font(.system(size: 15, weight: .bold))
                Spacer()
                if story.stage != .searching {
                    Button(action: story.back) { Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .frame(width: 23, height: 22).background(Color(red: 0.81, green: 0.25, blue: 0.15))
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(.white.opacity(0.8))) }
                        .buttonStyle(.plain).help(t("summer_back")).accessibilityLabel(t("summer_back"))
                }
            }.padding(.horizontal, 8).frame(height: 34).foregroundStyle(.white).background(xpTitleGradient)
            Group {
                if let photo = story.preview { photograph(photo, found: false) }
                else {
                    switch story.stage {
                    case .album, .restoredAlbum: album
                    case .foundPhoto: photograph(.height, found: true)
                    case .candidate: candidate
                    default: drive
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(xpCream)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(xpBlue, lineWidth: 3))
            .clipShape(RoundedRectangle(cornerRadius: 5)).shadow(color: .black.opacity(0.38), radius: 10, y: 6)
    }

    private var album: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("A:\\", systemImage: "folder.open").font(.system(size: 13, design: .monospaced)).padding(10)
            Divider()
            HStack(alignment: .center, spacing: 17) {
                ForEach(SummerPhoto.allCases) { photo in
                    Button { story.open(photo) } label: {
                        VStack(spacing: 10) {
                            if let art = picture(photo) {
                                Still(picture: art).aspectRatio(4/3, contentMode: .fit).padding(4).background(.white)
                                    .overlay(Rectangle().stroke(.gray.opacity(0.45)))
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 2).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5,4]))
                                    Image(systemName: "photo.badge.magnifyingglass").font(.system(size: 35))
                                }.foregroundStyle(xpBlue.opacity(0.68)).aspectRatio(4/3, contentMode: .fit)
                            }
                            Text(photo.filename).font(.system(size: 12, design: .monospaced))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(photo.filename + (photo == .height && story.stage == .album ? " · " + t("summer_missing") : ""))
                        .help(t(photo == .height && story.stage == .album ? "summer_missing" : photo.captionKey))
                }
            }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.white)
            Divider()
            HStack {
                Text("2002.08.18").font(.system(size: 12, design: .monospaced))
                Spacer()
                if story.stage == .restoredAlbum {
                    Button(action: story.finishAlbum) { Label(t("complete"), systemImage: "checkmark") }
                        .buttonStyle(XPButtonStyle()).keyboardShortcut(.defaultAction)
                }
            }.padding(9)
        }
    }

    private var drive: some View {
        VStack(spacing: 20) {
            FloppyIcon().frame(width: 84, height: 86)
            Text("A:   1.44 MB").font(.system(size: 16, design: .monospaced))
            if story.stage == .searching { ProgressView().controlSize(.small).accessibilityLabel(t("summer_search")) }
            else {
                Button(action: story.search) { Label(t(story.stage == .failed ? "retry" : "summer_search"), systemImage: "magnifyingglass") }
                    .buttonStyle(XPButtonStyle()).keyboardShortcut(.defaultAction)
                if story.stage == .failed { Text(t("preview_unavailable")).font(.caption) }
            }
        }
    }

    private var candidate: some View {
        Button(action: story.inspect) {
            VStack(spacing: 12) {
                Still(picture: story.recoveredImage).aspectRatio(4/3, contentMode: .fit)
                    .frame(maxWidth: 255).padding(5).background(.white).overlay(Rectangle().stroke(xpBlue))
                Label(SummerPhoto.height.filename, systemImage: "magnifyingglass.plus").font(.system(size: 14, design: .monospaced))
            }.padding(8).contentShape(Rectangle())
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction).help(t("photo")).accessibilityLabel(SummerPhoto.height.filename)
    }

    private func photograph(_ photo: SummerPhoto, found: Bool) -> some View {
        VStack(spacing: 0) {
            Still(picture: picture(photo)).aspectRatio(4/3, contentMode: .fit).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.105))
            HStack {
                Text(t(photo.captionKey)).font(.custom(language.fontName, size: 16))
                Spacer()
                Button(action: found ? story.putBack : story.back) {
                    Label(t(found ? "summer_return" : "summer_back"), systemImage: found ? "arrow.down.to.line" : "arrow.uturn.backward")
                }.buttonStyle(XPButtonStyle()).keyboardShortcut(.defaultAction)
            }.padding(10)
        }
    }
}

private struct FloppyIcon: View {
    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [xpBlue, Color(red: 0.12, green: 0.17, blue: 0.36)], startPoint: .topLeading, endPoint: .bottomTrailing))
            HStack { Spacer(); Rectangle().fill(Color(white: 0.2)).frame(width: 11) }
                .padding(.horizontal, 6).padding(.vertical, 3).frame(width: 48, height: 27)
                .background(LinearGradient(colors: [.gray, .white, .gray], startPoint: .leading, endPoint: .trailing))
            VStack(alignment: .leading, spacing: 5) {
                Color(red: 0.79, green: 0.40, blue: 0.27).frame(height: 5)
                Text("2002").font(.system(size: 13, weight: .semibold, design: .monospaced)).padding(.horizontal, 5)
                Divider()
            }.frame(width: 65, height: 42, alignment: .top).background(xpCream).offset(y: 37)
        }.accessibilityHidden(true)
    }
}
