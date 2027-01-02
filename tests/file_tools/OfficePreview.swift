import Foundation

func testOfficePreview() throws {
    // Remove the source files before previewing the in-memory package.
    func fixture(_ files: [String: String]) throws -> Data {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        for (name, content) in files {
            let url = directory.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try ArchiveService.run(executable: URL(fileURLWithPath: "/usr/bin/zip"),
                               arguments: ["-q", "document.zip"] + files.keys.sorted(),
                               directory: directory, password: nil, progress: ArchiveProgress())
        return try Data(contentsOf: directory.appendingPathComponent("document.zip"))
    }
    let package = try fixture([
        "word/document.xml": #"<w:p xmlns:w="urn:word"><w:r><w:t>你好 &amp; </w:t><w:t>Dog</w:t></w:r></w:p>"#,
        "content.xml": #"<text:p xmlns:text="urn:text">分<text:span><![CDATA[段]]></text:span><text:s/>Mac<text:s text:c="3"/>Book</text:p>"#,
        "ppt/slides/slide10.xml": #"<a:p xmlns:a="urn:a"><a:t>十</a:t></a:p>"#,
        "ppt/slides/slide2.xml": #"<a:p xmlns:a="urn:a"><a:t>二</a:t></a:p>"#,
        "xl/sharedStrings.xml": #"<sst><si><r><t>合</t></r><r><t>计</t></r><rPh sb="0" eb="2"><t>hé jì</t></rPh></si></sst>"#,
        "xl/worksheets/sheet1.xml": #"<row><c r="A1" t="s"><v>0</v></c><c r="C1"><f>1+1</f><v>2</v></c><c t="inlineStr"><is><t>東京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></is></c></row>"#,
        "word/media/image1.png": "ignored"
    ])
    let word = try ArchiveOfficePreview.text(package, extension: "DOCX")
    let document = try ArchiveOfficePreview.text(package, extension: "odt")
    let slides = try ArchiveOfficePreview.text(package, extension: "pptx")
    let sheet = try ArchiveOfficePreview.text(package, extension: "xlsx")
    precondition(word == "你好 & Dog" && document == "分段 Mac   Book")
    precondition(slides == "幻灯片 2\n二\n\n幻灯片 10\n十" && sheet == "工作表 1\n合计\t\t2\t東京")
    do {
        _ = try SystemArchiveReader.readZIPParts(package, names: ["word/document.xml", "content.xml"], limit: 100)
        fatalError("exceeded combined XML byte limit")
    } catch ArchiveReadError.previewTooLarge {}

    let manyStrings = try fixture([
        "xl/sharedStrings.xml": "<sst>" + (0...65_536).map { "<si><t>值\($0)</t></si>" }.joined() + "</sst>",
        "xl/worksheets/sheet1.xml": #"<row><c t="s"><v>65536</v></c><c t="s"><v>0</v></c></row>"#
    ])
    let indexed = try ArchiveOfficePreview.text(manyStrings, extension: "xlsx")
    precondition(indexed == "工作表 1\n值65536\t值0")

    let unsafe = try fixture([
        "word/document.xml": #"<!DOCTYPE t [<!ENTITY x "content">]><t>&x;</t>"#,
        "content.xml": #"<text:p xmlns:text="urn:text">a<text:s text:c="9223372036854775807"/>b</text:p>"#,
        "xl/sharedStrings.xml": "<sst><si><t>\(String(repeating: "x", count: 4_096))</t></si></sst>",
        "xl/worksheets/sheet1.xml": "<row>" + String(repeating: #"<c t="s"><v>0</v></c>"#, count: 500) + "</row>"
    ])
    let dtd = try ArchiveOfficePreview.text(unsafe, extension: "docx")
    let spaces = try ArchiveOfficePreview.text(unsafe, extension: "odt")
    precondition(spaces?.hasSuffix("（仅显示部分内容）") == true && spaces!.utf8.count < 513 * 1_024)
    let largeSheet = try ArchiveOfficePreview.text(unsafe, extension: "xlsx")
    precondition(dtd == nil && largeSheet?.hasSuffix("（仅显示部分内容）") == true)
    precondition(largeSheet!.utf8.count < 513 * 1_024)
}
