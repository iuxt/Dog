import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveMediaPreview: View {
    let data: Data
    let fileExtension: String
    let region: ArchiveMediaRegion?
    @State private var source: ArchiveMediaSource?
    @State private var failed = false

    nonisolated static func supports(_ ext: String) -> Bool {
        ["mp3", "aac", "m4a", "wav", "aif", "aiff", "aifc", "flac", "mp4", "m4v", "mov"].contains(ext.lowercased())
    }

    var body: some View {
        ZStack {
            if failed {
                Text((region?.count ?? data.count) > ArchiveBrowserService.previewLimit
                     ? "无法播放此文件，请解压后打开。" : "无法播放此文件，可尝试上方的“快速查看”。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            } else if let source, let item = source.player.currentItem {
                VStack(spacing: 16) {
                    if source.type.conforms(to: .audio) {
                        Image(systemName: "waveform").font(.system(size: 42)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        PlayerView(player: source.player)
                            .frame(maxWidth: 440).frame(height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 12)
                    } else {
                        PlayerView(player: source.player)
                    }
                }
                .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) {
                    if $0 == .failed { failed = true }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                  object: item)) { _ in failed = true }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear {
            source = ArchiveMediaSource(data: data, fileExtension: fileExtension, region: region)
            failed = source == nil
        }
        .onDisappear {
            source?.stop()
            source = nil
        }
    }

    private struct PlayerView: NSViewRepresentable {
        let player: AVPlayer

        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.updatesNowPlayingInfoCenter = false
            view.allowsVideoFrameAnalysis = false
            return view
        }

        func updateNSView(_ view: AVPlayerView, context: Context) {
            if view.player !== player { view.player = player }
        }
    }
}

/// AVFoundation asks for byte ranges through an opaque URL. Only this entry can be read.
final class ArchiveMediaSource: NSObject, AVAssetResourceLoaderDelegate {
    let type: UTType
    let player: AVPlayer
    private let asset: AVURLAsset
    private let data: Data
    private let region: ArchiveMediaRegion?

    @MainActor
    init?(data: Data, fileExtension: String, region: ArchiveMediaRegion? = nil) {
        let ext = fileExtension.lowercased()
        guard Self.matches(data, ext, size: region?.count ?? data.count), let type = UTType(filenameExtension: ext),
              let url = URL(string: "dog-media://preview/\(UUID()).\(ext)") else { return nil }
        self.data = data
        self.region = region
        self.type = type
        asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        player = AVPlayer()
        super.init()
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "dog.archive.media"))
        player.allowsExternalPlayback = false
        let item = AVPlayerItem(asset: asset)
        if region != nil { item.preferredForwardBufferDuration = 5 }
        player.replaceCurrentItem(with: item)
    }

    // Never pass playlists or other text disguised as media to AVPlayer.
    private static func matches(_ data: Data, _ ext: String, size: Int) -> Bool {
        guard data.count >= 12 else { return false }
        switch ext {
        case "mp3", "aac":
            return data.starts(with: "ID3".utf8) || (data.first == 0xff && data[data.startIndex + 1] & 0xe0 == 0xe0)
        case "flac": return data.starts(with: "fLaC".utf8)
        case "wav": return data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WAVE".utf8)
        case "aif", "aiff", "aifc":
            let form = data.dropFirst(8)
            return data.starts(with: "FORM".utf8) && (form.starts(with: "AIFF".utf8) || form.starts(with: "AIFC".utf8))
        case "mov": return isQuickTime(data, size: size)
        case "mp4", "m4v", "m4a": return data.first == 0 && data.dropFirst(4).starts(with: "ftyp".utf8)
        default: return false
        }
    }

    // Older QuickTime movies can omit ftyp. Follow only complete padding
    // atoms in the sampled prefix, without scanning payloads or reading ahead.
    private static func isQuickTime(_ data: Data, size: Int) -> Bool {
        var prefix = data.prefix(ArchiveByteStream.Preview.sampleSize)
        var remaining = size
        while prefix.count >= 8 {
            let short = prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            let header = short == 1 ? 16 : 8
            guard prefix.count >= header else { return false }
            var length = short == 0 ? UInt64(remaining) : UInt64(short)
            if short == 1 {
                length = prefix.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).bigEndian }
            }
            guard length >= header, length <= remaining else { return false }
            switch String(decoding: prefix.dropFirst(4).prefix(4), as: UTF8.self) {
            case "ftyp", "moov": return length >= header + 8
            case "mdat": return length > header
            case "free", "skip", "wide":
                guard length <= prefix.count else { return false }
                prefix = prefix.dropFirst(Int(length))
                remaining -= Int(length)
            default: return false
            }
        }
        return false
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !request.isCancelled, request.request.url == asset.url else { return false }
        let size = region?.count ?? data.count
        if let info = request.contentInformationRequest {
            if let allowed = info.allowedContentTypes, !allowed.isEmpty, !allowed.contains(type.identifier) { return false }
            info.contentType = type.identifier
            info.contentLength = Int64(size)
            info.isByteRangeAccessSupported = true
            info.isEntireLengthAvailableOnDemand = true
        }
        if let range = request.dataRequest {
            let length = range.requestsAllDataToEndOfResource ? size : range.requestedLength
            guard range.requestedOffset >= 0, range.requestedOffset <= size, length >= 0 else { return false }
            var start = Int(range.requestedOffset)
            let end = start + min(length, size - start)
            while start < end {
                guard !request.isCancelled else { return false }
                let count = min(ArchiveMediaRegion.chunkSize, end - start)
                do {
                    try autoreleasepool {
                        if let region { range.respond(with: try region.read(start: start, length: count)) }
                        else {
                            let index = data.startIndex + start
                            range.respond(with: data[index..<(index + count)])
                        }
                    }
                } catch {
                    request.finishLoading(with: error)
                    return true
                }
                start += count
            }
        }
        request.finishLoading()
        return true
    }

    @MainActor
    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        asset.cancelLoading()
        asset.resourceLoader.setDelegate(nil, queue: nil)
    }
}
