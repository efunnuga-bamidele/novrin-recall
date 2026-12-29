import Foundation

/// Goes through an XML part without building it. Nothing from outside, no entities, no document type.
enum Markup {
    /// Names come without their prefix.
    static func read(_ data: Data, start: @escaping (String, [String: String]) throws -> Void, end: @escaping (String) throws -> Void, text: @escaping (String) throws -> Void) throws {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) || data.prefix(4).contains(0) { throw Trouble(Reason.damaged) }
        // Entities can make a few bytes into gigabytes, or read other files. Office never writes them.
        for w in ["<!DOCTYPE", "<!ENTITY", "<!doctype"] where data.range(of: Data(w.utf8)) != nil { throw Trouble("It has something in it that no Office file has (a document type).") }
        let head = String(decoding: data.prefix(200), as: UTF8.self)
        if let r = head.range(of: "encoding=[\"'][^\"']*[\"']", options: .regularExpression), !["utf-8", "utf8", "us-ascii"].contains(head[r].dropFirst(10).dropLast().lowercased()) { throw Trouble(Reason.damaged) }
        let d = Reader(start, end, text), p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = d
        let isFine = p.parse()
        if let t = d.trouble { throw t }
        guard isFine else { throw Trouble(Reason.damaged) }
    }
    private final class Reader: NSObject, XMLParserDelegate {
        let start: (String, [String: String]) throws -> Void, end: (String) throws -> Void, text: (String) throws -> Void
        var trouble: (any Error)?, depth = 0
        init(_ s: @escaping (String, [String: String]) throws -> Void, _ e: @escaping (String) throws -> Void, _ t: @escaping (String) throws -> Void) { (start, end, text) = (s, e, t) }
        private func go(_ p: XMLParser, _ body: () throws -> Void) { guard trouble == nil else { return }; do { try body() } catch { trouble = error; p.abortParsing() } }
        private func bare(_ s: String) -> String { s.firstIndex(of: ":").map { String(s[s.index(after: $0)...]) } ?? s }
        func parser(_ p: XMLParser, didStartElement q: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            depth += 1
            go(p) { if depth > 250 { throw Trouble(Reason.damaged) }; try start(bare(q), a) }
        }
        func parser(_ p: XMLParser, didEndElement q: String, namespaceURI: String?, qualifiedName: String?) { depth -= 1; go(p) { try end(bare(q)) } }
        func parser(_ p: XMLParser, foundCharacters s: String) { go(p) { try text(s) } }
        func parser(_ p: XMLParser, foundCDATA d: Data) { go(p) { try text(String(decoding: d, as: UTF8.self)) } }
    }
}

/// The words of a web page. Scripts are not run, and nothing is loaded.
enum WebText {
    private static let silent: Set<String> = ["script", "style", "noscript", "template", "svg", "math", "object", "iframe", "select", "textarea"]
    private static let blocks: Set<String> = ["p", "div", "br", "li", "ul", "ol", "tr", "table", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "header", "footer", "nav", "main", "aside", "blockquote", "pre", "hr", "dt", "dd", "figcaption", "title", "form", "option", "button", "address", "details", "summary"]
    private static let names: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "aring": "å", "aelig": "æ", "ccedil": "ç", "iacute": "í", "igrave": "ì", "icirc": "î", "iuml": "ï", "ntilde": "ñ", "oacute": "ó", "ograve": "ò", "ocirc": "ô", "otilde": "õ", "oslash": "ø", "uacute": "ú", "ugrave": "ù", "ucirc": "û", "Eacute": "É", "Agrave": "À", "Ccedil": "Ç", "Ntilde": "Ñ", "euro": "€", "pound": "£", "copy": "©", "reg": "®", "ndash": "–", "mdash": "—", "hellip": "…", "laquo": "«", "raquo": "»", "bdquo": "„", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bull": "•", "middot": "·", "shy": "", "deg": "°", "times": "×", "sect": "§"]

    static func read(_ html: String) -> String {
        let u = Array(html.utf8)
        var out: [UInt8] = [], i = 0
        out.reserveCapacity(u.count / 2)
        func lower(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF8.self).lowercased() }
        func isLetter(_ c: UInt8) -> Bool { c >= 65 && c <= 90 || c >= 97 && c <= 122 }
        /// Behind the end tag of an element whose contents do not count.
        func skip(_ name: String, _ from: Int) -> Int {
            let want = Array(name.utf8)
            var k = from
            while k + 2 + want.count <= u.count {
                if u[k] == 60, u[k + 1] == 47, (0..<want.count).allSatisfy({ u[k + 2 + $0] | 32 == want[$0] | 32 }) { while k < u.count, u[k] != 62 { k += 1 }; return min(k + 1, u.count) }
                k += 1
            }
            return u.count
        }
        while i < u.count {
            let c = u[i]
            if c == 60, i + 1 < u.count {
                if u[i + 1] == 33 {
                    if i + 3 < u.count, u[i + 2] == 45, u[i + 3] == 45 { i += 4; while i < u.count, !(u[i] == 62 && u[i - 1] == 45 && u[i - 2] == 45) { i += 1 }; i += 1 } else { while i < u.count, u[i] != 62 { i += 1 }; i += 1 }
                    continue
                }
                let closes = u[i + 1] == 47, a = i + (closes ? 2 : 1)
                guard closes || isLetter(u[i + 1]) || u[i + 1] == 63 else { out.append(c); i += 1; continue }
                var b = a
                while b < u.count, isLetter(u[b]) || u[b] >= 48 && u[b] <= 57 { b += 1 }
                let name = lower(a, min(b, a + 20))
                // To the end of the tag; a > inside quotation marks does not end it
                var k = b, quote: UInt8 = 0
                while k < u.count { if quote != 0 { if u[k] == quote { quote = 0 } } else if u[k] == 34 || u[k] == 39 { quote = u[k] } else if u[k] == 62 { break }; k += 1 }
                // A quotation mark without its partner would swallow the page
                if k >= u.count { k = b; while k < u.count, u[k] != 62 { k += 1 } }
                i = min(k + 1, u.count)
                if !closes, silent.contains(name), i >= 2, u[i - 2] != 47 { i = skip(name, i) }
                if blocks.contains(name) { out.append(10) } else if name == "td" || name == "th" { out.append(32) }
                continue
            }
            if c == 38 {
                var k = i + 1
                while k < u.count, k - i < 12, u[k] != 59, u[k] > 32, u[k] != 38, u[k] != 60 { k += 1 }
                if k < u.count, u[k] == 59 {
                    let e = String(decoding: u[i + 1..<k], as: UTF8.self)
                    var s = names[e]
                    if e.hasPrefix("#") { let n = e.lowercased().hasPrefix("#x") ? UInt32(e.dropFirst(2), radix: 16) : UInt32(e.dropFirst()); s = n.flatMap(Unicode.Scalar.init).map { $0.value < 32 ? " " : String(Character($0)) } }
                    if let s { out.append(contentsOf: Array(s.utf8)); i = k + 1; continue }
                }
            }
            // Line ends in the source mean nothing
            out.append(c == 10 || c == 13 || c == 9 ? 32 : c)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
