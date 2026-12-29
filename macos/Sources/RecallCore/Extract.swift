import AppKit
import Foundation

/// A piece of a file: a page, a slide or a sheet.
public struct Page: Codable, Equatable, Sendable {
    /// From 1; 0 when the file has no pages.
    public var number: Int, label: String?, text: String
    public init(number: Int, label: String? = nil, text: String) { (self.number, self.label, self.text) = (number, label, text) }
}

/// Takes the text out of a file. Runs in the locked helper.
enum Extract {
    /// What was left out, or nil when all was read.
    typealias Note = String
    /// Counts the letters that may still come.
    final class Sink {
        private var room = Limits.letters
        private let body: (Page) throws -> Void
        private(set) var isFull = false
        init(_ body: @escaping (Page) throws -> Void) { self.body = body }
        func put(_ p: Page) throws {
            guard !isFull else { return }
            var p = p
            if p.text.count > room { p.text = String(p.text.prefix(room)); isFull = true }
            room -= p.text.count
            try body(p)
        }
        var note: Note? { isFull ? "Only the first 2 million letters were read." : nil }
    }

    static func read(_ data: Data, name: String, _ emit: @escaping (Page) throws -> Void) throws -> Note? {
        guard let kind = Kind(name: name) else { throw Trouble("The kind of file is not known.") }
        guard !data.isEmpty else { throw Trouble("The file is empty.") }
        let sink = Sink(emit), end = (name as NSString).pathExtension.lowercased()
        var note: Note?
        switch kind {
        case .text: try sink.put(Page(number: 0, text: plain(data)))
        case .web: try sink.put(Page(number: 0, text: web(data, isArchive: end == "webarchive")))
        case .document: if end == "rtf" || end == "doc" { try sink.put(Page(number: 0, text: rich(data, isWord: end == "doc"))) } else { note = try Office.document(data, sink) }
        case .table: note = try Office.table(data, sink)
        case .slides: note = try Office.slides(data, sink)
        case .pdf: note = try PDFText.read(data, sink)
        case .picture: note = try Pictures.read(data, sink)
        }
        return sink.note ?? note
    }

    static func plain(_ data: Data) throws -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { guard let s = String(data: data, encoding: .utf16) else { throw Trouble(Reason.damaged) }; return s }
        if data.prefix(8_000).contains(0) { throw Trouble("It is not a text, though its name says so.") }
        if let s = String(data: data, encoding: .utf8) { return s }
        // Older programs do not say which letters they use
        var s: NSString?
        let e = NSString.stringEncoding(for: data.prefix(200_000), encodingOptions: [.suggestedEncodingsKey: [String.Encoding.windowsCP1252, .shiftJIS, .japaneseEUC, .windowsCP1251, .windowsCP1250, .macOSRoman].map { NSNumber(value: $0.rawValue) }, .allowLossyKey: true], convertedString: &s, usedLossyConversion: nil)
        return String(data: data, encoding: String.Encoding(rawValue: e)) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    static func web(_ data: Data, isArchive: Bool) throws -> String {
        var data = data, named: String?
        if isArchive {
            guard let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], let m = p["WebMainResource"] as? [String: Any], let d = m["WebResourceData"] as? Data else { throw Trouble(Reason.damaged) }
            (data, named) = (d, m["WebResourceTextEncodingName"] as? String)
        }
        let head = String(decoding: data.prefix(4_000).map { $0 < 128 ? $0 : 63 }, as: UTF8.self)
        if named == nil, let r = head.range(of: "charset\\s*=\\s*[\"']?[A-Za-z0-9_:-]+", options: [.regularExpression, .caseInsensitive]) { named = head[r].split(whereSeparator: { "=\"' ".contains($0) }).last.map(String.init) }
        if let named, !["utf-8", "utf8"].contains(named.lowercased()), !data.starts(with: [0xEF, 0xBB, 0xBF]) {
            let e = CFStringConvertIANACharSetNameToEncoding(named as CFString)
            if e != kCFStringEncodingInvalidId, let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(e))) { return WebText.read(s) }
        }
        return WebText.read(try plain(data))
    }

    /// RTF and the old files of Word, with the reader of macOS.
    static func rich(_ data: Data, isWord: Bool) throws -> String {
        guard data.starts(with: isWord ? [0xD0, 0xCF, 0x11, 0xE0] : Array("{\\rtf".utf8)) else {
            // Many programs call RTF or web pages .doc
            if isWord, data.starts(with: Array("{\\rtf".utf8)) { return try rich(data, isWord: false) }
            throw Trouble(Reason.damaged)
        }
        guard let s = isWord ? NSAttributedString(docFormat: data, documentAttributes: nil) : NSAttributedString(rtf: data, documentAttributes: nil) else { throw Trouble(isWord ? "It is damaged or protected with a password." : Reason.damaged) }
        return s.string.replacingOccurrences(of: "\u{FFFC}", with: " ")
    }
}
