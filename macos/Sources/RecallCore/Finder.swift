import Foundation

/// What to look through.
public struct Filter: Equatable, Sendable {
    public var kinds: Set<Kind> = [], folder: String?, since: Date?, until: Date?
    public init(kinds: Set<Kind> = [], folder: String? = nil, since: Date? = nil, until: Date? = nil) { (self.kinds, self.folder, self.since, self.until) = (kinds, folder, since, until) }
    public var isEmpty: Bool { kinds.isEmpty && folder == nil && since == nil && until == nil }
}

/// One file that was found.
public struct Hit: Identifiable, Equatable, Sendable {
    public var id: Int64, folder: String, path: String, name: String, kind: Kind, changed: Date
    /// From 1; 0 when the file has no pages.
    public var page: Int, label: String?, passage: String
    public var hasWords: Bool, hasMeaning: Bool
    /// Only the name has the words.
    public var isName: Bool
    public var score: Double
    /// Letters of `passage` to mark: the same words, and words with a similar meaning.
    public var marks: [Range<Int>], related: [Range<Int>]
}

public struct Answer: Equatable, Sendable {
    public var hits: [Hit] = [], seconds = 0.0
    /// The question was in a language that can only be searched by words.
    public var isWordsOnly = false
    /// What the file means is not worked out yet.
    public var isEarly = false
    public init() {}
}

/// Searches the index by words and by meaning, and joins both.
final class Finder: @unchecked Sendable {
    /// How the two are joined; measured in `RankingTests`.
    struct Weights { var words = 1.0, power = 2.0, whole = 0.4, meaning = 0.7, floor: Float = 0.53, otherFloor: Float = 0.05, most = 15 }
    var weights = Weights()
    enum Way { case both, words, meaning }
    private let store: Store, meaning: Meaning
    init(_ store: Store, _ meaning: Meaning) { (self.store, self.meaning) = (store, meaning) }

    private func condition(_ f: Filter, _ folders: [String]) -> (String, [Database.Value]) {
        let few = f.folder.map { w in folders.filter { $0 == w } } ?? folders
        var sql = "f.folder in (\(few.map { _ in "?" }.joined(separator: ",")))", v: [Database.Value] = few.map { .text($0) }
        if !f.kinds.isEmpty { sql += " and f.kind in (\(f.kinds.map { "'\($0.rawValue)'" }.sorted().joined(separator: ",")))" }
        if let d = f.since { sql += " and f.changed>=?"; v.append(.int(Int64(d.timeIntervalSince1970 * 1e9))) }
        if let d = f.until { sql += " and f.changed<?"; v.append(.int(Int64(d.timeIntervalSince1970 * 1e9))) }
        return (sql, v)
    }
    private func allowed(_ d: Database, _ f: Filter, _ folders: [String], all: Int) throws -> Set<Int64>? {
        if f.isEmpty, try d.number("select count(distinct folder) from files where folder not in (\(folders.map { _ in "?" }.joined(separator: ",")))", folders.map { .text($0) }) == 0 { return nil }
        let (sql, v) = condition(f, folders)
        var out = Set<Int64>()
        try d.query("select f.id from files f where " + sql, v) { out.insert($0.int(0)) }
        return out
    }

    /// `folders` are those in the list now; what is left of others is never shown.
    func search(_ question: String, _ filter: Filter = Filter(), folders: [String], way: Way = .both, limit: Int = 100) throws -> Answer {
        let begin = ProcessInfo.processInfo.systemUptime
        var out = Answer()
        let question = String(question.prefix(1_000)), terms = Words.terms(question)
        guard !terms.isEmpty, !folders.isEmpty else { return out }
        try store.loadMatrix()
        // How rare each word is
        var rarity: [Words.Term: Double] = [:]
        struct Found { var words = 0.0, meaning = 0.0, wordsPassage: Int64?, meaningPassage: Int64?, body = 0.0, bodyPassage: Int64? }
        var found: [Int64: Found] = [:], allowed: Set<Int64>?
        try store.look { d in
            let all = Double(max(1, try d.number("select count(*) from passages")))
            for t in terms { rarity[t] = log((all + 1) / (Double(try d.number("select count(*) from words where words match ?", [.text(Words.match(t))])) + 1)) + 0.1 }
            allowed = try self.allowed(d, filter, folders, all: Int(all))
            guard way != .meaning else { return }
            let (sql, v) = condition(filter, folders), whole = terms.reduce(0) { $0 + rarity[$1]! }
            let exact = terms.filter { $0.words.count > 1 }.map(Words.match), any = terms.map(Words.match).joined(separator: " OR ")
            // Text in quotation marks has to be there
            let match = exact.isEmpty ? any : "(" + exact.joined(separator: " AND ") + ") AND (" + any + ")"
            var rows: [(id: Int64, file: Int64, seq: Int64, rank: Double, text: String)] = []
            try d.query("select p.id,p.file,p.seq,w.r,p.text from (select rowid i, bm25(words) r from words where words match ? order by r limit 4000) w join passages p on p.id=w.i join files f on f.id=p.file where \(sql) order by w.r limit 300", [.text(match)] + v) { rows.append(($0.int(0), $0.int(1), $0.int(2), -$0.real(3), $0.text(4))) }
            // With a narrow filter the best 4,000 may hold none that fit
            if rows.count < 20, !filter.isEmpty {
                rows = []
                try d.query("select p.id,p.file,p.seq,bm25(words) r,p.text from words join passages p on p.id=words.rowid join files f on f.id=p.file where words match ? and \(sql) order by r limit 300", [.text(match)] + v) { rows.append(($0.int(0), $0.int(1), $0.int(2), -$0.real(3), $0.text(4))) }
            }
            let top = rows.map(\.rank).max() ?? 1
            var covered: [Int64: Set<Words.Term>] = [:]
            for r in rows {
                let w = Words.tokens(r.text).map(\.word), here = terms.filter { t in t.words.count > 1 || w.contains(where: t.matches) }
                covered[r.file, default: []].formUnion(here)
                // How much of the question stands in this passage, and how well it fits. A passage with every word of it comes first
                // SQLite takes endings off in its own way; then at least one word is there
                let part = here.isEmpty ? (rarity.values.min() ?? 0) / whole : here.reduce(0) { $0 + rarity[$1]! } / whole, s = pow(part, weights.power) * (0.7 + 0.3 * r.rank / max(top, 1e-9)) + (part > 0.999 ? weights.whole : 0)
                if s > found[r.file]?.words ?? 0 { found[r.file, default: Found()].words = s; found[r.file]!.wordsPassage = r.id }
                if r.seq > 0, s > found[r.file]?.body ?? 0 { found[r.file]!.body = s; found[r.file]!.bodyPassage = r.id }
            }
            // The other words may stand elsewhere in the same file
            for (f, c) in covered where found[f] != nil { found[f]!.words += 0.25 * max(0, pow(c.reduce(0) { $0 + rarity[$1]! } / whole, weights.power) - found[f]!.words) }
        }
        if way != .words, terms.allSatisfy({ $0.words.count == 1 }) {
            let langs = try store.languages(), guesses = Meaning.guess(question, among: langs)
            out.isWordsOnly = !guesses.contains { meaning.quality($0.0) != .none }
            let byWord = Dictionary(rarity.map { ($0.key.words[0], $0.value) }) { a, _ in a }
            for (l, p) in guesses where meaning.quality(l) != .none {
                guard let q = meaning.question(question, lang: l, rarity: { byWord[Words.fold($0)] ?? 1 }) else { continue }
                let near = store.matrix.nearest(l, q, allowed: allowed, limit: 60, least: way == .meaning ? -1 : l == "en" ? weights.floor : weights.otherFloor)
                guard let top = near.first?.score else { continue }
                for (n, x) in near.enumerated() {
                    // Later places count less; and a list whose best is weak counts less as a whole
                    let strength = l == "en" ? Double(min(1, max(0.3, (top - 0.45) / 0.3))) : 0.75
                    let s = p * strength * (1 / (1 + 0.12 * Double(n))) * Double(max(0.01, x.score) / max(0.01, top))
                    if s > found[x.file]?.meaning ?? 0 { found[x.file, default: Found()].meaning = s; found[x.file]!.meaningPassage = x.passage }
                }
            }
        }
        let ranked = found.map { (id: $0.key, f: $0.value, s: weights.words * $0.value.words + weights.meaning * $0.value.meaning) }.sorted { $0.s != $1.s ? $0.s > $1.s : $0.id < $1.id }
        // What only means something similar is a guess; a long list of guesses helps nobody
        var guesses = 0
        let shown = ranked.filter { r in if r.f.words > 0 || way == .meaning { return true }; guesses += 1; return guesses <= weights.most }.prefix(limit)
        out.hits = try hits(shown.map { r in
            // The passage that has the words, unless only the name has them
            (r.id, r.f.bodyPassage ?? r.f.meaningPassage ?? r.f.wordsPassage!, r.f.words > 0, r.f.meaning > 0, r.f.words > 0 && r.f.bodyPassage == nil, r.s)
        }, question, terms)
        out.seconds = ProcessInfo.processInfo.systemUptime - begin
        return out
    }
    private func hits(_ all: [(file: Int64, passage: Int64, words: Bool, meaning: Bool, isName: Bool, score: Double)], _ question: String?, _ terms: [Words.Term]) throws -> [Hit] {
        var out: [Hit] = []
        try store.look { d in
            for h in all {
                try d.query("select f.folder,f.path,f.name,f.kind,f.changed,p.page,p.label,p.text,p.lang,p.seq from passages p join files f on f.id=p.file where p.id=? and f.id=?", [.int(h.passage), .int(h.file)]) { r in
                    let t = r.text(7), m = Words.marks(terms, in: t)
                    out.append(Hit(id: h.file, folder: r.text(0), path: r.text(1), name: r.text(2), kind: Kind(rawValue: r.text(3)) ?? .text, changed: Date(timeIntervalSince1970: Double(r.int(4)) / 1e9), page: Int(r.int(5)), label: r.optional(6), passage: r.int(9) == 0 ? "" : t, hasWords: h.words, hasMeaning: h.meaning, isName: h.isName, score: h.score, marks: r.int(9) == 0 ? [] : Self.numbers(m, t), related: []))
                    if question != nil, r.text(8) == "en", h.meaning, r.int(9) > 0 { out[out.count - 1].related = Self.numbers(meaning.related(question!, in: t).filter { x in !m.contains { $0.overlaps(x) } }, t) }
                }
            }
        }
        return out
    }
    static func numbers(_ r: [Range<String.Index>], _ s: String) -> [Range<Int>] {
        // Once along the text, not from its start for each
        var out: [Range<Int>] = [], at = s.startIndex, n = 0
        for x in r { n += s.distance(from: at, to: x.lowerBound); let k = s.distance(from: x.lowerBound, to: x.upperBound); out.append(n..<n + k); n += k; at = x.upperBound }
        return out
    }

    /// Files that are about the same.
    func like(_ file: Int64, _ filter: Filter = Filter(), folders: [String], limit: Int = 20) throws -> Answer {
        let begin = ProcessInfo.processInfo.systemUptime
        var out = Answer()
        try store.loadMatrix()
        guard let (l, v) = store.matrix.middle(of: file) else { out.isEarly = try store.isOpen(file, meaning.usable); out.isWordsOnly = !out.isEarly; return out }
        var allowed = try store.look { try self.allowed($0, filter, folders, all: 0) }
        allowed?.remove(file)
        let near = store.matrix.nearest(l, v, allowed: allowed, limit: limit + 1, least: l == "en" ? 0.6 : 0.2).filter { $0.file != file }.prefix(limit)
        out.hits = try hits(near.map { ($0.file, $0.passage, false, true, false, Double($0.score)) }, nil, [])
        out.seconds = ProcessInfo.processInfo.systemUptime - begin
        return out
    }
    /// The passages around one, to read on.
    func around(_ file: Int64, page: Int, passage: String) throws -> [String] {
        try store.look { d in
            guard let seq = try d.string("select seq from passages where file=? and page=? and text=? and seq>0 limit 1", [.int(file), .int(Int64(page)), .text(passage)]).flatMap({ Int64($0) }) else { return passage.isEmpty ? try self.start(d, file) : [passage] }
            var out: [String] = []
            try d.query("select text from passages where file=? and seq between ? and ? and page=? order by seq", [.int(file), .int(max(1, seq - 6)), .int(seq + 12), .int(Int64(page))]) { out.append($0.text(0)) }
            return out
        }
    }
    private func start(_ d: Database, _ file: Int64) throws -> [String] { var out: [String] = []; try d.query("select text from passages where file=? and seq>0 order by seq limit 12", [.int(file)]) { out.append($0.text(0)) }; return out }
}
