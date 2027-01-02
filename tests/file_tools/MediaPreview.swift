import AVFoundation
import Combine

@MainActor
func testMediaPreview() async throws {
    precondition(ArchiveMediaPreview.supports("MP4") && !ArchiveMediaPreview.supports("m3u8"))
    let playlist = Data("#EXTM3U\nhttps://example.invalid/chunk.ts".utf8)
    for ext in ["mp4", "mp3", "mov", "wav", "aifc", "aiff"] {
        precondition(ArchiveMediaSource(data: playlist, fileExtension: ext) == nil)
    }

    // One second of silence in an 8 kHz, 8-bit mono WAV.
    var wav = Data("RIFF".utf8)
    wav.append(contentsOf: [100, 31, 0, 0])
    wav.append(contentsOf: "WAVEfmt ".utf8)
    wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 1, 0, 64, 31, 0, 0, 64, 31, 0, 0, 1, 0, 8, 0])
    wav.append(contentsOf: "data".utf8)
    wav.append(contentsOf: [64, 31, 0, 0])
    wav.append(Data(repeating: 128, count: 8_000))
    try await checkPlayback(wav, ext: "WAV")
    // Four extra samples place the endpoint at 1.0005 s, between ticks of a 600 Hz timebase.
    var fractional = wav
    fractional[4] += 4  // RIFF chunk length
    fractional[40] += 4 // PCM data length
    fractional.append(Data(repeating: 128, count: 4))
    try await checkPreviewControls(fractional)
    // A short pulse in the second half should occupy only the corresponding waveform bars.
    var pulse = wav
    pulse.replaceSubrange(6_044..<6_244, with: repeatElement(UInt8(224), count: 200))
    let source = ArchiveMediaSource(data: pulse, fileExtension: "wav")!
    let peaks = await ArchiveAudioAnalysis.waveform(source.player.currentItem!.asset)
    precondition(!peaks.isEmpty && peaks.prefix(peaks.count / 2).allSatisfy { $0 == 0 } && peaks.max() == 1)
    source.stop()

    // The same second of silence encoded as little-endian 16-bit PCM.
    let silence = Data(repeating: 0, count: 16_000)
    let aifc = Data(base64Encoded: "Rk9STQAAPsBBSUZDRlZFUgAAAASigFFAQ09NTQAAABgAAQAAH0AAEEAL+gAAAAAAAABzb3d0AABTU05EAAA+iAAAAAAAAAAA")! + silence
    for ext in ["aiff", "aif", "aifc"] {
        precondition(ArchiveMediaPreview.supports(ext))
        try await checkPlayback(aifc, ext: ext)
    }

    // Legacy QuickTime with free, wide, mdat, moov atoms and no ftyp.
    let header = Data(base64Encoded: "AAAAFGZyZWVxdCAgAAACAHF0ICAAAAAId2lkZQAAPohtZGF0")!
    let moov = Data(base64Encoded: """
        AAACaW1vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAAH0AAAB9AAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAA
        AAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAH1dHJhawAAAFx0a2hkAAAAAwAAAAAAAAAAAAAAAQAA
        AAAAAB9AAAAAAAAAAAAAAAABAQAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAJGVkdHMA
        AAAcZWxzdAAAAAAAAAABAAAfQAAAAAAAAQAAAAABbW1kaWEAAAAgbWRoZAAAAAAAAAAAAAAAAAAAH0AAAB9Af/8AAAAAAC1oZGxy
        AAAAAG1obHJzb3VuAAAAAAAAAAAAAAAADFNvdW5kSGFuZGxlcgAAARhtaW5mAAAAEHNtaGQAAAAAAAAAAAAAACxoZGxyAAAAAGRo
        bHJ1cmwgAAAAAAAAAAAAAAAAC0RhdGFIYW5kbGVyAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAAsHN0YmwA
        AABMc3RzZAAAAAAAAAABAAAAPHNvd3QAAAAAAAAAAQAAAAAAAAAAAAEAEAAAAAAfQAAAAAAAGGNoYW4AAAAAAGQAAQAAAAAAAAAA
        AAAAGHN0dHMAAAAAAAAAAQAAH0AAAAABAAAAHHN0c2MAAAAAAAAAAQAAAAEAAB9AAAAAAQAAABRzdHN6AAAAAAAAAAIAAB9AAAAA
        FHN0Y28AAAAAAAAAAQAAACQ=
        """, options: .ignoreUnknownCharacters)!
    try await checkPlayback(header + silence + moov, ext: "mov")
    func reject(_ bogus: Data) {
        precondition(ArchiveMediaSource(data: bogus, fileExtension: "mov") == nil)
    }
    reject(Data([0, 0, 0, 4]) + Data("free".utf8) + header + silence)
    reject(Data([0, 0, 0, 1]) + Data("wide".utf8) + Data(repeating: 255, count: 8))
    let skip = Data([0, 0, 2, 0]) + Data("skip".utf8) + Data(repeating: 0, count: 504)
    reject(skip + header + silence)
    reject(Data([0, 0, 0, 8]) + Data("free".utf8) + playlist)
}

@MainActor
private func checkPreviewControls(_ wav: Data) async throws {
    var details = ""
    let audio = ArchiveMediaPlayback(data: wav, fileExtension: "wav", region: nil) { details = $0 }!
    try await waitForBrowser { audio.duration > 0 && audio.player.currentItem?.status == .readyToPlay }
    precondition(audio.isAudio && audio.duration == 1.0005 && details == "0:01")
    audio.cycleSpeed()
    audio.toggleMute()
    precondition(audio.speed == 1.25 && audio.isMuted && audio.player.isMuted && audio.player.rate == 0)
    audio.skip(5)
    // Wait for AVPlayer's actual seek result, skipping the optimistic position in seek(to:).
    var reported = 0.0
    let observation = audio.$position.dropFirst().sink { reported = $0 }
    try await waitForBrowser { reported > 0.9 }
    observation.cancel()
    precondition(reported == audio.duration && audio.player.rate == 0)
    audio.togglePlay()
    try await waitForBrowser { audio.isPlaying && (0.05..<0.8).contains(audio.player.currentTime().seconds) }
    audio.togglePlay()
    audio.skip(-5)
    precondition(audio.position == 0)
    audio.seek(to: 0.5)
    audio.seek(to: .nan)
    precondition(audio.position == 0.5)
    audio.stop()
    precondition(audio.player.currentItem == nil)
    precondition(ArchiveMediaPlayback.time(3672) == "1:01:12")
}

@MainActor
private func checkPlayback(_ data: Data, ext: String) async throws {
    guard let media = ArchiveMediaSource(data: data, fileExtension: ext),
          let item = media.player.currentItem, let asset = item.asset as? AVURLAsset else {
        fatalError("expected a \(ext) preview")
    }
    precondition(!asset.url.isFileURL && asset.referenceRestrictions == .forbidAll)
    let deadline = ContinuousClock.now + .seconds(5)
    while item.status == .unknown && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    precondition(item.status == .readyToPlay && item.duration.seconds == 1 && media.player.rate == 0)
    media.stop()
    precondition(media.player.currentItem == nil && asset.resourceLoader.delegate == nil)
}
