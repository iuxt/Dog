import PDFKit
import ImageIO

func testInlinePreview() throws {
    let render = ArchivePreparedPreview.render
    let csv = "项目,备注,价格\r\n\"甲,乙\",\"他说\"\"好\"\"\n谢谢\",3.50\r\n,,,\r\n"
    guard case let .table(table, original) = try render(Data(csv.utf8), "表格.CSV") else {
        fatalError("missing CSV preview")
    }
    precondition(original.text == csv && !original.truncated && !table.truncated && table.columnCount == 4 && table.rows.count == 3)
    precondition(original.lines.count == 4 && original.encoding == "UTF-8")
    precondition(table.recordSummary == "3 条记录 · 4 列")
    precondition(table.rows[1] == ["甲,乙", "他说\"好\"\n谢谢", "3.50"] && table.rows[2] == ["", "", "", ""])
    let tsv = Data(String(repeating: "1\t2\n", count: 1_001).utf8)
    guard case let .table(partial, rowsSource) = try render(tsv, "data.tsv") else { fatalError("missing TSV preview") }
    precondition(!rowsSource.truncated && rowsSource.lines.count == 1_001)
    precondition(partial.truncated && partial.rows.count == 1_000 && partial.columnCount == 2)
    precondition(partial.recordSummary == "部分内容 · 1000 条记录 · 2 列")
    guard case .text = try render(Data("\"bad,record".utf8), "file.csv") else { fatalError("missing source") }

    // The 2 MiB text boundary falls after "123" in a longer numeric value.
    let row = String(repeating: "x", count: 4_093) + ",0\n"
    let rows = String(repeating: row, count: 511) + String(repeating: "y", count: 4_092) + ",123456789\n"
    guard case let .table(clipped, source) = try render(Data(rows.utf8), "prices.csv") else {
        fatalError("missing partial CSV preview")
    }
    precondition(source.truncated && source.text.hasSuffix(",123") && clipped.truncated && clipped.rows.count == 511)
    precondition(clipped.recordSummary == "部分内容 · 511 条记录 · 2 列")
    let quoted = try ArchivePreviewTable("name\ttext\r\nDog\t\"a\nb", separator: "\t", truncated: true)
    precondition(quoted?.rows == [["name", "text"]])
    let complete = try ArchivePreviewTable("item,123", separator: ",", truncated: false)
    precondition(complete?.rows == [["item", "123"]])

    let pdf = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 200, height: 200)
    let context = CGContext(consumer: CGDataConsumer(data: pdf)!, mediaBox: &page, nil)!
    for _ in 1...2 { context.beginPDFPage(nil); context.fill(page); context.endPDFPage() }
    context.closePDF()
    guard case .pdf(let document) = try render(pdf as Data, "sample.pdf") else { fatalError("missing PDF preview") }
    precondition(document.pageCount == 2 && document.documentURL == nil)
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    guard case .image(let image) = try render(png, "image") else { fatalError("unrecognized PNG") }
    precondition(image.width == 1 && image.height == 1 && image.format == "PNG")
    try testPreviewImage()
    guard case .empty = try render(Data(), "empty") else { fatalError("missing empty state") }
    try testBinaryPreview()
}

private func testBinaryPreview() throws {
    let binary = Data(repeating: 0, count: 513)
    guard case let .binary(sample, note) = try ArchivePreparedPreview.render(binary, name: "blob.bin") else {
        fatalError("missing binary preview")
    }
    precondition(note.contains("512") && sample == binary.prefix(512))
    for (width, columns) in [(274, 8), (480, 12), (643, 16), (840, 24)] {
        let dump = ArchiveHexDump(width: CGFloat(width))
        precondition(dump.columns == columns && dump.lineWidth <= CGFloat(width))
        let rows = String(dump.format(sample).characters).split(separator: "\n")
        precondition(rows.count == (sample.count + columns - 1) / columns)
        precondition(rows[1].hasPrefix(String(format: "%04X  ", columns)))
    }
    let dump = ArchiveHexDump(width: 274)
    let rows = String(dump.format(Data([0, 31, 32, 65, 90, 126, 127, 255, 66])).characters).split(separator: "\n")
    precondition(rows[0] == "0000  00 1F 20 41  5A 7E 7F FF  .. AZ~..")
    precondition(rows[1].hasPrefix("0008  42 ") && rows[1].hasSuffix("  B") && rows[1].count == rows[0].count - 7)
}

private func testPreviewImage() throws {
    let context = CGContext(data: nil, width: 2400, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData()
    let jpeg = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(jpeg, context.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
    precondition(CGImageDestinationFinalize(jpeg))
    guard case let .image(photo) = try ArchivePreparedPreview.render(bytes as Data, name: "photo") else {
        fatalError("Missing rotated JPEG")
    }
    precondition(photo.format == "JPEG" && photo.width == 1200 && photo.height == 2400)
    precondition(photo.thumbnail.width == 800 && photo.thumbnail.height == 1600)
    let viewport = CGSize(width: 600, height: 400)
    let size = CGSize(width: photo.thumbnail.width, height: photo.thumbnail.height)
    let fit = ArchiveImageLayout(image: size, viewport: viewport, rotated: false, zoom: 1)
    precondition(fit.size == CGSize(width: 200, height: 400) && fit.travel == .zero)
    let rotated = ArchiveImageLayout(image: size, viewport: viewport, rotated: true, zoom: 2)
    precondition(rotated.size == CGSize(width: 600, height: 1200))
    precondition(rotated.constrained(CGSize(width: -500, height: 500)) == CGSize(width: -300, height: 100))
}
