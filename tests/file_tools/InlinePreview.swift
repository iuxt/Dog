import PDFKit

func testInlinePreview() throws {
    let render = ArchivePreparedPreview.render
    let csv = "项目,备注,价格\r\n\"甲,乙\",\"他说\"\"好\"\"\n谢谢\",3.50\r\n,,,\r\n"
    guard case let .table(table, original, false) = try render(Data(csv.utf8), "表格.CSV") else {
        fatalError("missing CSV preview")
    }
    precondition(original == csv && !table.truncated && table.columnCount == 4 && table.rows.count == 3)
    precondition(table.rows[1] == ["甲,乙", "他说\"好\"\n谢谢", "3.50"] && table.rows[2] == ["", "", "", ""])
    let tsv = Data(String(repeating: "1\t2\n", count: 1_001).utf8)
    guard case let .table(partial, _, false) = try render(tsv, "data.tsv") else { fatalError("missing TSV preview") }
    precondition(partial.truncated && partial.rows.count == 1_000 && partial.columnCount == 2)
    guard case .text = try render(Data("\"bad,record".utf8), "file.csv") else { fatalError("missing source") }

    // The 2 MiB text boundary falls after "123" in a longer numeric value.
    let row = String(repeating: "x", count: 4_093) + ",0\n"
    let rows = String(repeating: row, count: 511) + String(repeating: "y", count: 4_092) + ",123456789\n"
    guard case let .table(clipped, source, true) = try render(Data(rows.utf8), "prices.csv") else {
        fatalError("missing partial CSV preview")
    }
    precondition(source.hasSuffix(",123") && clipped.truncated && clipped.rows.count == 511)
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
    precondition(image.width == 1 && image.height == 1)
    guard case .empty = try render(Data(), "empty") else { fatalError("missing empty state") }
    guard case let .binary(dump, note) = try render(Data(repeating: 0, count: 513), "blob.bin") else {
        fatalError("missing binary preview")
    }
    precondition(note.contains("512") && dump.split(separator: "\n").count == 64)
}
