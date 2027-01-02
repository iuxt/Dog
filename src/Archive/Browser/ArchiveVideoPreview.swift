import AVKit
import SwiftUI

struct ArchiveVideoPreview: View {
    @ObservedObject var playback: ArchiveMediaPlayback
    let onExpand: () -> Void
    let isExpanded: Bool

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size
            let fitted = AVMakeRect(aspectRatio: playback.videoSize, insideRect: CGRect(origin: .zero, size: available))
            // Letterbox very narrow or panoramic clips so the transport still fits.
            let width = min(available.width, max(232, fitted.width))
            let height = min(available.height, max(116, fitted.height))
            ZStack(alignment: .bottom) {
                PlayerView(player: playback.player).allowsHitTesting(false).accessibilityHidden(true)
                playOverlay(size: min(64, max(46, width * 0.13)))
                controls(compact: width < 395)
            }
            .frame(width: width, height: height)
            .background(.black)
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .position(x: available.width / 2, y: available.height / 2)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func playOverlay(size: CGFloat) -> some View {
        Button(action: playback.togglePlay) {
            ZStack {
                Color.clear
                if !playback.isPlaying {
                    Image(systemName: "play.fill").font(.system(size: size * 0.46))
                        .padding(.leading, 3).frame(width: size, height: size)
                        .background(.black.opacity(0.42), in: Circle())
                        .background(.ultraThinMaterial, in: Circle())
                        .environment(\.colorScheme, .dark)
                        .overlay(Circle().strokeBorder(.white.opacity(0.34)))
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityHidden(true)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 8) {
            Button(action: playback.togglePlay) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 24, height: 26)
            }
            .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
            Text(ArchiveMediaPlayback.time(playback.position))
            progress.disabled(playback.duration <= 0)
            Text(ArchiveMediaPlayback.time(playback.duration))
            Button(action: playback.cycleSpeed) {
                Text(playback.speed.formatted() + "×").frame(width: 35, height: 26)
            }.help("播放速度")
            Button(action: onExpand) {
                Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .frame(width: 24, height: 26)
            }
            .accessibilityLabel(isExpanded ? "退出放大" : "放大查看")
            .help(isExpanded ? "退出放大" : "放大查看")
        }
        .lineLimit(1).monospacedDigit().font(.system(size: compact ? 11 : 12, weight: .medium))
        .padding(.horizontal, compact ? 8 : 13).padding(.bottom, compact ? 3 : 10)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
                .padding(.top, compact ? -18 : -30).allowsHitTesting(false)
        }
    }

    private var progress: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 10)
            let x = playback.duration > 0 ? width * min(1, playback.position / playback.duration) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.4)).frame(width: width, height: 4)
                Capsule().fill(.white).frame(width: x, height: 4)
                Circle().fill(.white).frame(width: 10, height: 10).offset(x: x - 5)
            }
            .padding(.horizontal, 5).frame(height: 26)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                playback.seek(to: ($0.location.x - 5) / width * playback.duration)
            })
        }
        .frame(minWidth: 32).frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("视频进度")
        .accessibilityValue(ArchiveMediaPlayback.time(playback.position))
        .accessibilityAdjustableAction { playback.skip($0 == .increment ? 5 : -5) }
    }

    private struct PlayerView: NSViewRepresentable {
        let player: AVPlayer

        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.controlsStyle = .none
            view.updatesNowPlayingInfoCenter = false
            view.allowsVideoFrameAnalysis = false
            view.videoGravity = .resizeAspect
            return view
        }

        func updateNSView(_ view: AVPlayerView, context: Context) {
            if view.player !== player { view.player = player }
        }
    }
}
