import Foundation

func testPreviewText() throws {
    let source = "<script>let 值 = 42</script>\n"
    for name in ["README", ".env", "main.rs", "试验.odd", "index.html", "Notes.md"] {
        let preview = ArchivePreviewText.decode(Data(source.utf8), name: name)
        precondition(preview?.text == source && preview?.truncated == false)
    }
    let bom = Data([0xef, 0xbb, 0xbf]) + Data(source.utf8)
    precondition(ArchivePreviewText.decode(bom, name: "text.txt")?.text == source)
    for encoding in [String.Encoding.utf16, .utf32] {
        precondition(ArchivePreviewText.decode(source.data(using: encoding)!, name: "log")?.text == source)
    }
    let chinese = Data([0xc4, 0xe3, 0xba, 0xc3])
    precondition(ArchivePreviewText.decode(chinese, name: "旧文件.TXT")?.text == "你好")
    precondition(ArchivePreviewText.decode(chinese, name: "旧文件.TXT")?.encoding == "GB18030")
    let lines = ArchiveTextLines("🌲\r\n\n中\rA\u{2028}B\n")
    precondition(lines.starts == [0, 4, 5, 7, 9])
    precondition(lines.number(at: 4) == 2 && lines.number(at: 6) == nil)
    precondition(ArchiveTextLines("").count == 0)
    precondition(ArchivePreviewText.decode(chinese, name: "binary.bin") == nil)
    for bytes: [UInt8] in [[0, 65], [65, 1, 66], [0xff, 0xfe, 65], [0xff, 0xd8, 0xff]] {
        precondition(ArchivePreviewText.decode(Data(bytes), name: "misleading.txt") == nil)
    }

    let plist = try PropertyListSerialization.data(fromPropertyList: ["城市": ["上海"]], format: .binary, options: 0)
    let xml = ArchivePreviewText.decode(plist, name: "settings.plist")?.text
    precondition(xml?.contains("<string>上海</string>") == true)
    precondition(ArchivePreviewText.decode(plist.prefix(18), name: "broken.plist") == nil)
    let shared = Array(repeating: String(repeating: "A", count: 1_024), count: 2_100)
    let references = try PropertyListSerialization.data(fromPropertyList: shared, format: .binary, options: 0)
    precondition(ArchivePreviewText.decode(references, name: "expanded.plist") == nil)

    let limit = 2 * 1_024 * 1_024
    let split = Data(repeating: 65, count: limit - 2) + Data("测试".utf8)
    let clipped = ArchivePreviewText.decode(split, name: "long.log")
    precondition(clipped?.truncated == true && clipped?.text.utf8.count == limit - 2)
    let wide = String(repeating: "字", count: limit / 3 + 1).data(using: .utf16)!
    let expanded = ArchivePreviewText.decode(wide, name: "wide.log")
    precondition(expanded?.truncated == true && expanded?.text.utf8.count == limit - 2)
    precondition(expanded?.text.last == "字")
}
