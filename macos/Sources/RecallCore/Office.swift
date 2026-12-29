import Foundation

/// The texts of Word, Excel and PowerPoint files.
enum Office {
    private static func part(_ z: inout Zip, _ name: String) throws -> Data? { try z.read(name) }
    /// Where the links of a part lead: number to name. Links to the outside are left out.
    private static func links(_ z: inout Zip, of name: String) throws -> [String: (name: String, type: String)] {
        let folder = (name as NSString).deletingLastPathComponent, file = (name as NSString).lastPathComponent
        guard let d = try z.read("\(folder)/_rels/\(file).rels") else { return [:] }
        var out: [String: (String, String)] = [:]
        try Markup.read(d) { n, a in
            guard n == "Relationship", let id = a["Id"], let t = a["Target"], a["TargetMode"] != "External" else { return }
            var parts = t.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
            for p in t.split(separator: "/") { if p == ".." { _ = parts.popLast() } else if p != "." { parts.append(String(p)) } }
            out[id] = (parts.joined(separator: "/"), a["Type"].map { ($0 as NSString).lastPathComponent } ?? "")
        } end: { _ in } text: { _ in }
        return out
    }
    /// The words of a Word or PowerPoint part, line by line.
    private static func text(_ d: Data) throws -> String {
        var out = "", isOn = false, hidden = 0, field = 0, room = Limits.letters * 2
        try Markup.read(d) { n, _ in
            if hidden > 0 { hidden += 1; return }
            switch n {
            // The same text once more, for older programs; and slide numbers
            case "Fallback": hidden = 1
            case "fld": field += 1
            case "t": isOn = field == 0
            case "tab", "ptab": out += " "
            case "br", "cr": out += "\n"
            case "noBreakHyphen": out += "-"
            default: break
            }
        } end: { n in
            if hidden > 0 { hidden -= 1; return }
            switch n {
            case "fld": field = max(0, field - 1)
            case "t": isOn = false
            case "p": out += "\n"
            case "tc": if out.hasSuffix("\n") { out.removeLast() }; out += " · "
            case "tr": if out.hasSuffix(" · ") { out.removeLast(3) }; out += "\n"
            default: break
            }
        } text: { s in
            guard isOn, hidden == 0 else { return }
            room -= s.utf8.count
            if room > 0 { out += s }
        }
        return out
    }

    static func document(_ data: Data, _ sink: Extract.Sink) throws -> Extract.Note? {
        var z = try Zip(data)
        let main = try links(&z, of: "/x").values.first { $0.type == "officeDocument" }?.name ?? "word/document.xml"
        guard let d = try part(&z, main) else { throw Trouble(Reason.damaged) }
        try sink.put(Page(number: 0, text: text(d)))
        for (_, l) in try links(&z, of: main).sorted(by: { $0.key < $1.key }) where ["header", "footer", "footnotes", "endnotes", "comments"].contains(l.type) {
            if let d = try part(&z, l.name) { let t = try text(d); if t.contains(where: \.isLetter) { try sink.put(Page(number: 0, text: t)) } }
        }
        return nil
    }

    static func slides(_ data: Data, _ sink: Extract.Sink) throws -> Extract.Note? {
        var z = try Zip(data)
        guard let d = try part(&z, "ppt/presentation.xml") else { throw Trouble(Reason.damaged) }
        let l = try links(&z, of: "ppt/presentation.xml")
        var order: [String] = []
        try Markup.read(d) { n, a in if n == "sldId", let k = a.first(where: { $0.key.hasSuffix(":id") })?.value, let s = l[k] { order.append(s.name) } } end: { _ in } text: { _ in }
        for (n, name) in order.prefix(Limits.pages).enumerated() {
            guard let d = try part(&z, name) else { continue }
            var t = try text(d)
            for x in try links(&z, of: name).values where x.type == "notesSlide" { if let d = try part(&z, x.name) { t += "\n" + (try text(d)) } }
            try sink.put(Page(number: n + 1, label: "Slide \(n + 1)", text: t))
        }
        return order.count > Limits.pages ? "Only the first 3,000 slides were read." : nil
    }

    static func table(_ data: Data, _ sink: Extract.Sink) throws -> Extract.Note? {
        var z = try Zip(data)
        guard let d = try part(&z, "xl/workbook.xml") else { throw Trouble(Reason.damaged) }
        let l = try links(&z, of: "xl/workbook.xml")
        var sheets: [(String, String)] = [], is1904 = false
        try Markup.read(d) { n, a in
            if n == "workbookPr" { is1904 = ["1", "true"].contains(a["date1904"] ?? "") }
            if n == "sheet", let k = a.first(where: { $0.key.hasSuffix(":id") })?.value, let s = l[k] { sheets.append((a["name"] ?? "", s.name)) }
        } end: { _ in } text: { _ in }
        // Texts stand once for all sheets
        var shared: [String] = []
        if let s = l.values.first(where: { $0.type == "sharedStrings" }), let d = try part(&z, s.name) {
            var now = "", isOn = false, sound = 0
            try Markup.read(d) { n, _ in if n == "si" { now = "" } else if n == "rPh" { sound += 1 } else if n == "t" { isOn = sound == 0 } } end: { n in if n == "si" { shared.append(now) } else if n == "rPh" { sound -= 1 } else if n == "t" { isOn = false } } text: { if isOn { now += $0 } }
        }
        let dates = try l.values.first { $0.type == "styles" }.flatMap { try part(&z, $0.name) }.map(dateStyles) ?? []
        for (n, s) in sheets.prefix(Limits.pages).enumerated() {
            guard let d = try part(&z, s.1) else { continue }
            var out = "", type = "", style = -1, value = "", isOn = false, isFirst = true, room = Limits.letters * 2
            try Markup.read(d) { n, a in
                switch n {
                case "row": isFirst = true
                case "c": type = a["t"] ?? "n"; style = a["s"].flatMap { Int($0) } ?? -1; value = ""
                case "v": isOn = true
                case "t": isOn = true
                default: break
                }
            } end: { n in
                switch n {
                case "v", "t": isOn = false
                case "row": out += "\n"
                case "c":
                    var v = value
                    if type == "s" { v = Int(value).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "" }
                    else if type == "b" { v = "" }
                    else if type == "n", dates.contains(style), let x = Double(value), x >= 1, x < 2_958_466 { v = day(x, is1904) }
                    else if type == "n", value.contains("."), let x = Double(value) { v = String(format: "%.10g", x) }
                    room -= v.utf8.count
                    if !v.isEmpty, room > 0 { out += (isFirst ? "" : " · ") + v; isFirst = false }
                default: break
                }
            } text: { if isOn, value.utf8.count < 100_000 { value += $0 } }
            for x in try links(&z, of: s.1).values.sorted(by: { $0.name < $1.name }) where x.type == "comments" { if let d = try part(&z, x.name) { out += "\n" + (try text(d)) } }
            try sink.put(Page(number: n + 1, label: s.0, text: s.0 + "\n" + out))
        }
        return nil
    }
    /// Which looks show a number as a date.
    private static func dateStyles(_ d: Data) throws -> Set<Int> {
        var own: Set<Int> = Set(14...17).union([22]).union(27...36).union(50...58), out = Set<Int>(), n = 0, isIn = false
        try Markup.read(d) { e, a in
            if e == "numFmt", let id = a["numFmtId"].flatMap({ Int($0) }), let f = a["formatCode"] {
                let bare = f.replacingOccurrences(of: "\"[^\"]*\"|\\[[^\\]]*\\]|\\\\.", with: "", options: .regularExpression).lowercased()
                if bare.contains("y") || bare.contains("d") { own.insert(id) }
            } else if e == "cellXfs" { isIn = true } else if e == "xf", isIn { if let id = a["numFmtId"].flatMap({ Int($0) }), own.contains(id) { out.insert(n) }; n += 1 }
        } end: { if $0 == "cellXfs" { isIn = false } } text: { _ in }
        return out
    }
    private static func day(_ x: Double, _ is1904: Bool) -> String {
        // Excel counts a 29 February 1900 that never was
        let days = Int(x) + (is1904 ? 1_462 : 0) - 25_569
        let z = days + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097, yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153, d = doy - (153 * mp + 2) / 5 + 1, m = mp < 10 ? mp + 3 : mp - 9
        return String(format: "%04d-%02d-%02d", yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }
}
