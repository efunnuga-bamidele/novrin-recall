import Foundation

/// The meanings of all passages in memory, by language, to be compared with a question in one go.
final class Matrix: @unchecked Sendable {
    private struct Block { var ids: [Int32] = [], files: [Int32] = [], numbers: [Int8] = [], scales: [Float] = [], width = 0, dead = 0 }
    private let turn = NSLock()
    private var blocks: [String: Block] = [:], loaded = false
    var isLoaded: Bool { get { turn.withLock { loaded } } set { turn.withLock { loaded = newValue } } }

    func clear() { turn.withLock { blocks = [:]; loaded = false } }
    /// Nothing is kept before the first search has loaded everything.
    func add(_ v: [(id: Int64, file: Int64, lang: String, vector: [Int8])], isLoading: Bool = false) {
        turn.withLock {
            guard loaded || isLoading else { return }
            for x in v {
                var b = blocks.removeValue(forKey: x.lang) ?? Block()
                if b.width == 0 { b.width = x.vector.count }
                if x.vector.count == b.width, b.width > 0 {
                    b.ids.append(Int32(truncatingIfNeeded: x.id)); b.files.append(Int32(truncatingIfNeeded: x.file)); b.numbers.append(contentsOf: x.vector)
                    let n = x.vector.reduce(Float(0)) { $0 + Float($1) * Float($1) }
                    b.scales.append(n > 0 ? 1 / n.squareRoot() : 0)
                }
                blocks[x.lang] = b
            }
        }
    }
    func remove(files: Set<Int64>) {
        guard !files.isEmpty else { return }
        let f = Set(files.map { Int32(truncatingIfNeeded: $0) })
        turn.withLock {
            for k in blocks.keys {
                var b = blocks.removeValue(forKey: k)!
                for n in b.files.indices where b.files[n] >= 0 && f.contains(b.files[n]) {
                    b.files[n] = -1; b.dead += 1
                    for i in n * b.width..<(n + 1) * b.width { b.numbers[i] = 0 }
                }
                if b.dead > 1_000, b.dead * 4 > b.files.count {
                    var c = Block(); c.width = b.width
                    for n in b.files.indices where b.files[n] >= 0 { c.ids.append(b.ids[n]); c.files.append(b.files[n]); c.scales.append(b.scales[n]); c.numbers.append(contentsOf: b.numbers[n * b.width..<(n + 1) * b.width]) }
                    b = c
                }
                blocks[k] = b
            }
        }
    }
    /// The best passage of each file, best first. `allowed` nil means all.
    func nearest(_ lang: String, _ q: [Int8], allowed: Set<Int64>?, limit: Int, least: Float) -> [(file: Int64, passage: Int64, score: Float)] {
        guard let b = turn.withLock({ blocks[lang] }), b.width == q.count, !b.ids.isEmpty else { return [] }
        let n = q.reduce(Float(0)) { $0 + Float($1) * Float($1) }
        guard n > 0 else { return [] }
        let k = 1 / n.squareRoot(), count = b.ids.count, w = b.width
        var scores = [Float](repeating: 0, count: count)
        let parts = max(1, min(8, count / 10_000))
        scores.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            b.numbers.withUnsafeBufferPointer { a in b.scales.withUnsafeBufferPointer { s in q.withUnsafeBufferPointer { q in
                nonisolated(unsafe) let a = a, s = s, q = q
                DispatchQueue.concurrentPerform(iterations: parts) { p in
                    for r in count * p / parts..<count * (p + 1) / parts {
                        var sum: Int32 = 0
                        let row = a.baseAddress! + r * w
                        for i in 0..<w { sum &+= Int32(row[i]) &* Int32(q[i]) }
                        out[r] = Float(sum) * s[r] * k
                    }
                }
            } } }
        }
        var best: [Int32: Int] = [:]
        let few = allowed.map { Set($0.map { Int32(truncatingIfNeeded: $0) }) }
        for r in 0..<count where scores[r] >= least && b.files[r] >= 0 {
            if let few, !few.contains(b.files[r]) { continue }
            if let o = best[b.files[r]], scores[o] >= scores[r] { continue }
            best[b.files[r]] = r
        }
        return best.sorted { scores[$0.value] != scores[$1.value] ? scores[$0.value] > scores[$1.value] : $0.key < $1.key }.prefix(limit).map { (Int64($0.key), Int64(b.ids[$0.value]), scores[$0.value]) }
    }
    /// What a file is about on the whole, in the language most of it is written in.
    func middle(of file: Int64) -> (lang: String, vector: [Int8])? {
        turn.withLock {
            var out: (String, [Int8])?, most = 0
            for (l, b) in blocks {
                let rows = b.files.indices.filter { b.files[$0] == Int32(truncatingIfNeeded: file) }
                guard rows.count > most else { continue }
                most = rows.count
                var sum = [Float](repeating: 0, count: b.width)
                for r in rows { for i in 0..<b.width { sum[i] += Float(b.numbers[r * b.width + i]) * b.scales[r] } }
                out = (l, Meaning.small(sum.map(Double.init)))
            }
            return out
        }
    }
    var count: Int { turn.withLock { blocks.values.reduce(0) { $0 + $1.ids.count - $1.dead } } }
}
