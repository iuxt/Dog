import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveAudioPreview: View {
    @ObservedObject var playback: ArchiveMediaPlayback
    let byteCount: Int
    @Environment(\.colorScheme) private var scheme
    @State private var artwork: CGImage?
    @State private var peaks: [CGFloat] = []
    @GestureState private var scrubbing: Double?

    private var time: Double { scrubbing ?? playback.position }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let gap = min(22, size.width * 0.04, size.height * 0.06)
            let height = min(76, size.height * 0.15)
            let side = min(218, size.height * 0.43, size.width * 0.52, size.height - height - 2 * gap - 86)
            VStack(spacing: gap) {
                if side > 36 { cover(side: side) }
                VStack(spacing: 6) {
                    timeline.frame(height: height).disabled(playback.duration <= 0)
                    HStack {
                        Text(ArchiveMediaPlayback.time(time))
                        Spacer()
                        Text(ArchiveMediaPlayback.time(playback.duration))
                    }
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                controls(spacing: min(24, max(10, size.width * 0.04)))
            }
            .frame(width: min(455, size.width * 0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RadialGradient(colors: [.mint.opacity(0.13), .clear],
                center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: size.width * 0.65))
        }
        .task(id: ObjectIdentifier(playback.player), priority: .utility) {
            artwork = nil
            peaks = []
            guard byteCount <= 8 * 1_024 * 1_024, let asset = playback.player.currentItem?.asset else { return }
            // Avoid scanning entries the user is just passing over with the arrow keys.
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let image = await ArchiveAudioAnalysis.cover(asset)
            guard !Task.isCancelled else { return }
            artwork = image
            let waveform = await ArchiveAudioAnalysis.waveform(asset)
            if !Task.isCancelled { peaks = waveform }
        }
    }

    private func cover(side: CGFloat) -> some View {
        Group {
            if let artwork {
                Image(decorative: artwork, scale: 1).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(red: 0.55, green: 0.81, blue: 0.78),
                    Color(red: 0.15, green: 0.48, blue: 0.54), Color(red: 0.09, green: 0.19, blue: 0.34)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        Image(systemName: "music.note").font(.system(size: side * 0.45, weight: .medium))
                            .foregroundStyle(.white.gradient).shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
        .accessibilityHidden(true)
    }

    private var slider: some View {
        Slider(value: Binding(get: { min(playback.duration, playback.position) }, set: { playback.seek(to: $0) }),
               in: 0...max(0.01, playback.duration)) { Text("音频进度") }
            .labelsHidden().accessibilityValue(ArchiveMediaPlayback.time(time))
    }

    @ViewBuilder private var timeline: some View {
        if peaks.isEmpty {
            slider
        } else {
            GeometryReader { geometry in
                let duration = playback.duration
                let width = max(geometry.size.width, 1)
                let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
                Canvas { context, size in
                    let step = size.width / CGFloat(peaks.count)
                    var bars = Path()
                    for (index, peak) in peaks.enumerated() {
                        let height = max(2, peak * size.height * 0.94)
                        let rect = CGRect(x: (CGFloat(index) + 0.15) * step, y: (size.height - height) / 2,
                                          width: step * 0.7, height: height)
                        bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
                    }
                    let muted = Color(red: 0.46, green: 0.53, blue: 0.59)
                    context.fill(bars, with: .color(muted.opacity(scheme == .dark ? 1 : 0.57)))
                    let x = size.width * fraction
                    context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.blue))
                    context.clip(to: Path(CGRect(x: 0, y: 0, width: x, height: size.height)))
                    context.fill(bars, with: .color(.blue))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($scrubbing) { value, state, _ in
                        state = min(1, max(0, value.location.x / width)) * duration
                    }
                    .onEnded { playback.seek(to: min(1, max(0, $0.location.x / width)) * duration) })
                .accessibilityRepresentation { slider }
            }
        }
    }

    private func controls(spacing: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(action: playback.cycleSpeed) {
                Text(playback.speed.formatted() + "×").font(.body.weight(.medium)).frame(width: 40, height: 32)
            }.help("播放速度")
            Spacer(minLength: 0)
            HStack(spacing: spacing) {
                Button { playback.skip(-5) } label: { Label("后退 5 秒", systemImage: "gobackward.5") }
                    .help("后退 5 秒").disabled(playback.duration <= 0)
                Button(action: playback.togglePlay) {
                    Label(playback.isPlaying ? "暂停" : "播放", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 21)).foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .frame(width: 47, height: 47).background(Circle().fill(.primary))
                }
                .help(playback.isPlaying ? "暂停" : "播放")
                Button { playback.skip(5) } label: { Label("前进 5 秒", systemImage: "goforward.5") }
                    .help("前进 5 秒").disabled(playback.duration <= 0)
            }.font(.system(size: 23))
            Spacer(minLength: 0)
            Button(action: playback.toggleMute) {
                Label(playback.isMuted ? "取消静音" : "静音",
                      systemImage: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 16)).frame(width: 40, height: 32)
            }.help(playback.isMuted ? "取消静音" : "静音")
        }
        .buttonStyle(.plain).labelStyle(.iconOnly)
    }
}

// Analyze only small entries, using the player's existing bounded archive reader.
enum ArchiveAudioAnalysis {
    static func cover(_ asset: AVAsset) async -> CGImage? {
        guard let metadata = try? await asset.load(.commonMetadata), !Task.isCancelled,
              let item = metadata.first(where: { $0.commonKey == .commonKeyArtwork }),
              let data = try? await item.load(.dataValue), data.count <= 4 * 1_024 * 1_024, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type == .jpeg || type == .png,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 440
        ] as CFDictionary)
    }

    static func waveform(_ asset: AVAsset) async -> [CGFloat] {
        guard let duration = try? await asset.load(.duration).seconds, (0.1...300).contains(duration),
              let track = try? await asset.loadTracks(withMediaType: .audio).first, !Task.isCancelled,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 8_000
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let expected = Int(duration * Double(rate))
        var peaks = [UInt16](repeating: 0, count: 112)
        var pcm = [Int16](repeating: 0, count: 32_768)
        var offset = 0
        while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() {
            let count = buffer.numSamples
            guard count > 0, count <= pcm.count, offset + count <= expected + rate,
                  let block = buffer.dataBuffer, block.dataLength == count * 2,
                  CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 2, destination: &pcm) == noErr
            else { return [] }
            for value in pcm.prefix(count) {
                let index = min(peaks.count - 1, offset * peaks.count / expected)
                peaks[index] = max(peaks[index], value.magnitude)
                offset += 1
            }
        }
        guard !Task.isCancelled, reader.status == .completed, let maximum = peaks.max(), maximum > 0 else { return [] }
        return peaks.map { sqrt(CGFloat($0) / CGFloat(maximum)) }
    }
}
