// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import SwiftUI

final class VideoSurfaceView: NSView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> VideoSurfaceView {
        let view = VideoSurfaceView()
        view.wantsLayer = true
        view.videoLayer.videoGravity = .resizeAspect
        view.videoLayer.player = player
        return view
    }
    func updateNSView(_ view: VideoSurfaceView, context: Context) {
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }
    static func dismantleNSView(_ view: VideoSurfaceView, coordinator: ()) { view.videoLayer.player = nil }
}

@MainActor private final class PlaybackScrub: ObservableObject {
    @Published var editing = false
    @Published var position = 0.0
}

struct VideoPlaybackBar: View {
    let player: AVPlayer
    let language: InterfaceLanguage
    var sourceOffset = 0
    @StateObject private var scrub = PlaybackScrub()

    private func t(_ key: String) -> String { I18n.text(key, language: language) }
    private func stamp(_ time: Double) -> String {
        guard time.isFinite, time >= 0, time < Double(Int32.max) else { return "–:––" }
        let s = Int(time)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    private func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    private func togglePlay() {
        if player.timeControlStatus != .paused { player.pause(); return }
        let end = player.currentItem?.duration.seconds ?? .nan
        if end.isFinite, end > 0, player.currentTime().seconds >= end - 0.01 { seek(0) }
        player.play()
    }

    var body: some View {
        GeometryReader { viewport in
          TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let end = player.currentItem?.duration.seconds ?? .nan
            let seekable = end.isFinite && end > 0 && end < Double(Int32.max)
            let limit = seekable ? end : 1
            let clock = player.currentTime().seconds
            let elapsed = scrub.editing ? scrub.position : (clock.isFinite ? max(0, clock) : 0)
            HStack(spacing: 9) {
                Button(action: togglePlay) {
                    Image(systemName: player.timeControlStatus == .paused ? "play.fill" : "pause.fill").frame(width: 18)
                }.buttonStyle(XPButtonStyle()).keyboardShortcut(.space, modifiers: [])
                    .help(t("play_pause")).accessibilityLabel(t("play_pause")).accessibilityIdentifier("video-play")
                Text(stamp(elapsed + Double(sourceOffset))).monospacedDigit()
                Slider(value: Binding(get: { min(limit, elapsed) }, set: { value in
                    scrub.position = value
                    if !scrub.editing { seek(value) }
                }), in: 0...limit, onEditingChanged: { active in
                    if active { scrub.position = min(limit, elapsed) }
                    else if scrub.editing { seek(scrub.position) }
                    scrub.editing = active
                }).disabled(!seekable).accessibilityLabel(t("play_position")).accessibilityIdentifier("video-seek")
                Text(stamp(end + Double(sourceOffset))).monospacedDigit()
                Button { player.isMuted.toggle() } label: {
                    Image(systemName: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 19)
                }.buttonStyle(.plain).help(t("mute_sound")).accessibilityLabel(t("mute_sound"))
                if viewport.size.width >= 450 {
                  Slider(value: Binding(get: { player.isMuted ? 0 : Double(player.volume) }, set: {
                    player.volume = Float($0); player.isMuted = false
                }), in: 0...1).frame(width: 55).accessibilityLabel(t("sound_volume"))
                  Menu {
                    ForEach([0.5, 1, 1.5, 2], id: \.self) { rate in
                        Button(rate.formatted() + "×") {
                            let playing = player.timeControlStatus != .paused
                            player.defaultRate = Float(rate)
                            if playing { player.rate = Float(rate) }
                        }
                    }
                } label: { Text(player.defaultRate.formatted() + "×") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(t("play_speed")).help(t("play_speed"))
                }
            }.frame(maxHeight: .infinity)
          }
        }.frame(height: 35)
        .font(.system(size: 11)).padding(.horizontal, 12)
        .background(xpCream).tint(xpBlue).accessibilityIdentifier("video-controls")
    }
}
