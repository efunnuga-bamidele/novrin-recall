import Foundation
import Testing
@testable import RecallCore

/// Invented documents and questions. `m` questions share no important word with the document that answers them, `h` are the same but were written
/// after everything was set and never used for setting anything, `w` have words of the document, `n` have no answer.
struct Bench {
    struct Document { let id, title: String; var text = ""; var asks: [Character: [String]] = [:] }
    var documents: [Document] = [], nothing: [String] = []
    init(_ names: [String]) {
        for f in names {
            for l in try! String(contentsOf: Bundle.module.url(forResource: f, withExtension: "txt", subdirectory: "Bench")!, encoding: .utf8).split(separator: "\n") {
                let p = l.dropFirst(2).components(separatedBy: " | ")
                if l.hasPrefix("# ") { documents.append(Document(id: p[0], title: p[1])) } else if l.hasPrefix("? n") { nothing.append(p[1]) } else if l.hasPrefix("? ") { documents[documents.count - 1].asks[l.dropFirst(2).first!, default: []].append(p[1]) } else { documents[documents.count - 1].text += l }
            }
        }
    }
}
/// An index in memory's place on the disk, filled without files.
final class Shelf {
    let box = Sandbox(), store: Store, meaning = Meaning(), finder: Finder
    private var count: Int64 = 0
    init() { store = Store(folder: box.place); _ = try! store.open(); finder = Finder(store, meaning) }
    func add(_ all: [(name: String, text: String)], folder: String = "f") throws {
        var l = Walker.Listing()
        for x in all { count += 1; l.files.append(Found(path: x.name, size: 1, changed: count * 1_000_000_000, device: 1, number: count)) }
        let texts = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.text) })
        try store.apply(l, folder: folder, starts: all.map(\.name))
        while let n = try store.next(folders: [folder]) { try store.keep(n, [Page(number: 0, text: texts[n.x.path]!)], note: nil) }
    }
    func learn() throws {
        while case let b = try store.withoutVector(meaning.usable, 256), !b.isEmpty { try store.keep(b.map { ($0, meaning.passage($0.text, title: Words.title($0.name), lang: $0.lang) ?? []) }) }
    }
}
struct Score: CustomStringConvertible {
    var first = 0, five = 0, all = 0, sum = 0.0
    mutating func add(_ rank: Int?) { all += 1; if let r = rank { first += r == 1 ? 1 : 0; five += r <= 5 ? 1 : 0; sum += 1 / Double(r) } }
    var description: String { all == 0 ? "-" : "\(first * 100 / all) % / \(five * 100 / all) % (\(all))" }
}

@Suite(.serialized) struct RankingTests {
    func measure(_ s: Shelf, _ b: Bench, _ kind: Character, _ way: Finder.Way) throws -> Score {
        var out = Score()
        for d in b.documents { for q in d.asks[kind] ?? [] { out.add(try s.finder.search(q, folders: ["f"], way: way).hits.firstIndex { $0.name == "\(d.id) \(d.title).txt" }.map { $0 + 1 }) } }
        return out
    }
    @Test func findsWhatWasMeant() throws {
        for f in ["english", "german", "french", "spanish", "japanese"] {
            let b = Bench([f]), s = Shelf()
            guard f == "english" ? s.meaning.usable.contains("en") : s.meaning.usable.count > 1 else { print("  \(f): this Mac has no model"); continue }
            try s.add(b.documents.map { ("\($0.id) \($0.title).txt", $0.text) })
            try s.learn()
            for k in ["m", "h", "w"] as [Character] { print("  \(f) \(k): words", try measure(s, b, k, .words), " meaning", try measure(s, b, k, .meaning), " both", try measure(s, b, k, .both)) }
            let word = try measure(s, b, "w", .both), h = try measure(s, b, "h", .both), plain = try measure(s, b, "h", .words)
            #expect(word.first * 100 >= word.all * 95 && h.five >= plain.five * 2 && h.five * 100 >= h.all * 50)
            let empty = try b.nothing.map { try s.finder.search($0, folders: ["f"]).hits.count }
            print("  \(f) questions without an answer give", empty)
        }
    }
    /// The same questions with 3,000 other documents around.
    @Test func findsItInACrowd() throws {
        let b = Bench(["english"]), s = Shelf()
        guard s.meaning.usable.contains("en") else { return }
        try s.add(b.documents.map { ("\($0.id) \($0.title).txt", $0.text) })
        let bank = try String(contentsOf: Bundle.module.url(forResource: "crowd", withExtension: "txt", subdirectory: "Bench")!, encoding: .utf8).split(separator: "\n").map(String.init)
        var seed: UInt64 = 7
        func any() -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) }
        try s.add((0..<3_000).map { n in ("Paper \(n).txt", (0..<5).map { _ in bank[any() % bank.count] }.joined(separator: " ")) })
        try s.learn()
        for k in ["m", "h", "w"] as [Character] { print("  crowd \(k): words", try measure(s, b, k, .words), " meaning", try measure(s, b, k, .meaning), " both", try measure(s, b, k, .both)) }
        #expect(try measure(s, b, "w", .both).first >= 46)
    }
}
