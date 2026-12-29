#if DEBUG
import AppKit
import Foundation

/// Makes invented files of every kind, for the tests, the demo and the self-test.
public enum Samples {
    static func x(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static func links(_ l: [(String, String, String)]) -> Data { Data((head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + l.map { "<Relationship Id=\"\($0.0)\" Type=\"\(office)/\($0.1)\" Target=\"\($0.2)\"/>" }.joined() + "</Relationships>").utf8) }

    public static func docx(_ paragraphs: [String], note: String? = nil, extra: String = "") -> Data {
        let w = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
        func p(_ s: String) -> String { "<w:p><w:r><w:t xml:space=\"preserve\">\(x(s))</w:t></w:r></w:p>" }
        var parts = [("_rels/.rels", links([("rId1", "officeDocument", "word/document.xml")])), ("word/document.xml", Data((head + "<w:document \(w)><w:body>" + paragraphs.map(p).joined() + extra + "</w:body></w:document>").utf8))]
        if let note { parts += [("word/_rels/document.xml.rels", links([("rId1", "footnotes", "footnotes.xml")])), ("word/footnotes.xml", Data((head + "<w:footnotes \(w)><w:footnote w:id=\"1\">" + p(note) + "</w:footnote></w:footnotes>").utf8))] }
        return try! ZipWriter.write(parts.map { (name: $0.0, data: $0.1) })
    }
    public static func xlsx(_ sheets: [(String, [[String]])]) -> Data {
        let m = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        var shared: [String] = [], parts: [(String, Data)] = []
        for (n, s) in sheets.enumerated() {
            let rows = s.1.map { r in "<row>" + r.map { c in
                if c.hasPrefix("date:") { return "<c s=\"1\"><v>\(c.dropFirst(5))</v></c>" }
                if Double(c) != nil { return "<c><v>\(c)</v></c>" }
                shared.append(c)
                return "<c t=\"s\"><v>\(shared.count - 1)</v></c>"
            }.joined() + "</row>" }.joined()
            parts.append(("xl/worksheets/sheet\(n + 1).xml", Data((head + "<worksheet \(m)><sheetData>\(rows)</sheetData></worksheet>").utf8)))
        }
        parts.append(("xl/workbook.xml", Data((head + "<workbook \(m) xmlns:r=\"\(office)\"><sheets>" + sheets.enumerated().map { "<sheet name=\"\(x($1.0))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined() + "</sheets></workbook>").utf8)))
        parts.append(("xl/_rels/workbook.xml.rels", links(sheets.indices.map { ("rId\($0 + 1)", "worksheet", "worksheets/sheet\($0 + 1).xml") } + [("rIdS", "sharedStrings", "sharedStrings.xml"), ("rIdT", "styles", "styles.xml")])))
        parts.append(("xl/sharedStrings.xml", Data((head + "<sst \(m)>" + shared.map { "<si><t>\(x($0))</t></si>" }.joined() + "</sst>").utf8)))
        parts.append(("xl/styles.xml", Data((head + "<styleSheet \(m)><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>").utf8)))
        return try! ZipWriter.write(parts.map { (name: $0.0, data: $0.1) })
    }
    public static func pptx(_ slides: [(text: [String], note: String?)]) -> Data {
        let n = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:r=\"\(office)\""
        func p(_ s: String) -> String { "<a:p><a:r><a:t>\(x(s))</a:t></a:r></a:p>" }
        var parts: [(String, Data)] = []
        for (k, s) in slides.enumerated() {
            // The files are numbered backwards: only the list says in which order they come
            let file = slides.count - k
            parts.append(("ppt/slides/slide\(file).xml", Data((head + "<p:sld \(n)><p:txBody>" + s.text.map(p).joined() + "<a:p><a:fld type=\"slidenum\"><a:t>77</a:t></a:fld></a:p></p:txBody></p:sld>").utf8)))
            if let t = s.note { parts += [("ppt/slides/_rels/slide\(file).xml.rels", links([("rId1", "notesSlide", "../notesSlides/notesSlide\(file).xml")])), ("ppt/notesSlides/notesSlide\(file).xml", Data((head + "<p:notes \(n)>" + p(t) + "</p:notes>").utf8))] }
        }
        parts.append(("ppt/presentation.xml", Data((head + "<p:presentation \(n)><p:sldIdLst>" + slides.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rId\($0)\"/>" }.joined() + "</p:sldIdLst></p:presentation>").utf8)))
        parts.append(("ppt/_rels/presentation.xml.rels", links(slides.indices.map { ("rId\($0)", "slide", "slides/slide\(slides.count - $0).xml") })))
        return try! ZipWriter.write(parts.map { (name: $0.0, data: $0.1) })
    }
    private static func write(_ s: String, in r: NSRect, size: Double) {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = size * 0.35
        let t = NSMutableAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black, .paragraphStyle: p])
        // The first line is a heading
        t.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size * 1.5), range: (s as NSString).lineRange(for: NSRange(location: 0, length: 0)))
        t.draw(in: r)
    }
    /// `scanned` makes pages that are only pictures.
    public static func pdf(_ pages: [String], scanned: Bool = false, password: String? = nil) -> Data {
        let d = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary })!
        for p in pages {
            c.beginPDFPage(nil)
            if scanned { c.draw(Pictures.draw(NSSize(width: 1_240, height: 1_754)) { write(p, in: NSRect(x: 120, y: 120, width: 1_000, height: 1_514), size: 28) }, in: box) } else {
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                write(p, in: NSRect(x: 60, y: 60, width: 475, height: 722), size: 13)
                NSGraphicsContext.current = nil
            }
            c.endPDFPage()
        }
        c.closePDF()
        return d as Data
    }
    public static func picture(_ text: String, width: Int = 1_100, height: Int = 700, type: NSBitmapImageRep.FileType = .png) -> Data {
        NSBitmapImageRep(cgImage: Pictures.draw(NSSize(width: width, height: height)) { write(text, in: NSRect(x: 50, y: 40, width: width - 100, height: height - 80), size: 26) }).representation(using: type, properties: [:])!
    }
    public static func rtf(_ s: String) -> Data { let a = NSAttributedString(string: s); return a.rtf(from: NSRange(location: 0, length: a.length), documentAttributes: [:])! }
    public static func doc(_ s: String) -> Data { let a = NSAttributedString(string: s); return a.docFormat(from: NSRange(location: 0, length: a.length), documentAttributes: [:])! }
}
#endif
