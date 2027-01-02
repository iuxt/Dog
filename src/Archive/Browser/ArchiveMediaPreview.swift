import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveMediaPreview: View {
    let data: Data
    let fileExtension: String
    let region: ArchiveMediaRegion?
    var onMetadata: (String) -> Void = { _ in }
    var onExpand: () -> Void = {}
    var isExpanded = false
    @State private var playback: ArchiveMediaPlayback?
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
            } else if let playback, let item = playback.player.currentItem {
                Group {
                    if playback.isAudio {
                        ArchiveAudioPreview(playback: playback, byteCount: region?.count ?? data.count)
                    } else {
                        ArchiveVideoPreview(playback: playback, onExpand: onExpand, isExpanded: isExpanded)
                    }
                }
                .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) {
                    if $0 == .failed { fail() }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                  object: item).receive(on: RunLoop.main)) { _ in fail() }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear {
            playback = ArchiveMediaPlayback(data: data, fileExtension: fileExtension, region: region, onMetadata: onMetadata)
            failed = playback == nil
        }
        .onDisappear {
            playback?.stop()
            playback = nil
        }
    }

    private func fail() {
        failed = true
        playback?.stop()
        playback = nil
    }
}

/// One transport per selected entry. The player and its observers survive resizing the preview.
@MainActor
final class ArchiveMediaPlayback: ObservableObject {
    private let source: ArchiveMediaSource
    private var observations = Set<AnyCancellable>()
    var player: AVPlayer { source.player }
    var isAudio: Bool { source.type.conforms(to: .audio) }
    @Published private var endTime = CMTime.zero
    var duration: Double { endTime.seconds }
    @Published private(set) var position = 0.0
    @Published private(set) var videoSize = CGSize(width: 16, height: 9)
    @Published private(set) var isPlaying = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var isMuted = false

    init?(data: Data, fileExtension: String, region: ArchiveMediaRegion?, onMetadata: @escaping (String) -> Void) {
        guard let source = ArchiveMediaSource(data: data, fileExtension: fileExtension, region: region),
              let item = source.player.currentItem else { return nil }
        self.source = source
        item.publisher(for: \.duration).removeDuplicates()
            .combineLatest(item.publisher(for: \.presentationSize).removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self] time, size in
                guard let self else { return }
                var details = [String]()
                if !self.isAudio, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite {
                    self.videoSize = size
                    details.append(String(format: "%.0f × %.0f", size.width, size.height))
                }
                if time.seconds.isFinite, time.seconds > 0 {
                    self.endTime = time
                    details.append(Self.time(time.seconds))
                }
                if !details.isEmpty { onMetadata(details.joined(separator: "  ·  ")) }
            }.store(in: &observations)
        player.publisher(for: \.timeControlStatus)
            .map { $0 != .paused }.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] in self?.isPlaying = $0 }.store(in: &observations)
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) {
            [weak self] time in
            MainActor.assumeIsolated {
                if time.seconds.isFinite { self?.position = max(0, time.seconds) }
            }
        }
        AnyCancellable { [player] in player.removeTimeObserver(token) }.store(in: &observations)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.position = self.duration
            }.store(in: &observations)
    }

    func togglePlay() {
        if player.timeControlStatus != .paused { player.pause(); return }
        if duration > 0, position >= duration { seek(to: 0) }
        player.rate = speed
    }

    func seek(to seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        position = min(max(0, seconds), duration)
        // Rounding down the endpoint lets the time observer move us just short of replay.
        let target = position == duration ? endTime : CMTime(seconds: position, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    func cycleSpeed() {
        let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]
        speed = rates.first { $0 > speed } ?? rates[0]
        if player.timeControlStatus != .paused { player.rate = speed }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    static func time(_ seconds: Double) -> String {
        guard seconds >= 0, let total = Int(exactly: seconds.rounded()) else { return "0:00" }
        let minutes = total / 60
        let prefix = minutes < 60 ? "\(minutes)" : String(format: "%ld:%02ld", minutes / 60, minutes % 60)
        return prefix + String(format: ":%02ld", total % 60)
    }

    func stop() {
        observations.removeAll()
        source.stop()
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
