import Foundation
import Testing
@testable import RecallCore

/// Takes about a minute, so only when asked: `RECALL_BIG=20000 swift test --filter BigTests`. Real files, through the locked helper, as in the app.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RECALL_BIG"] != nil)) struct BigTests {
    @Test func staysQuick() throws {
        let count = Int(ProcessInfo.processInfo.environment["RECALL_BIG"]!)!, b = Bed(), bank = try String(contentsOf: Bundle.module.url(forResource: "crowd", withExtension: "txt", subdirectory: "Bench")!, encoding: .utf8)
        let sentences = bank.split(separator: "\n").map { String($0.dropLast()) } + Bench(["english"]).documents.map(\.text).flatMap { $0.components(separatedBy: ". ") }.filter { $0.count > 20 }
        var r = SystemRandomNumberGenerator()
        for n in 0..<count { b.box.write("d\(n / 200)/letter \(n).txt", (0..<18).map { _ in sentences.randomElement(using: &r)! }.joined(separator: ". ") + (n == count / 2 ? " The kestrelbridge opens in May." : "")) }
        try b.start()
        let begin = Date.now
        try b.engine.add(b.box.docs)
        b.until("read", 1_200) { (try? b.engine.store.counts().values.first).map { $0.all == count && $0.waiting == 0 } ?? false }
        let read = Date.now
        b.until("learned", 1_200) { b.engine.isAtRest }
        let learned = Date.now
        func time(_ body: () throws -> Void) rethrows -> Double { let t = ProcessInfo.processInfo.systemUptime; try body(); return ProcessInfo.processInfo.systemUptime - t }
        var top: String?; let first = try time { top = try b.engine.search("kestrelbridge").hits.first?.name }; #expect(top == "letter \(count / 2).txt")
        var all: [Double] = []
        for q in ["how do I get rid of ants in the kitchen", "invoice for the roof", "what does the doctor say about my back", "holiday by the sea", "kestrelbridge", "the car does not start", "recipe with apples", "contract with the landlord"] { all.append(try time { _ = try b.engine.search(q) }) }
        let like = try time { _ = try b.engine.like(try b.engine.search("kestrelbridge").hits[0].id) }
        b.box.write("d0/new.txt", "The merlinbridge is closed.")
        let noticed = Date.now
        b.until("noticed", 60) { b.names("merlinbridge") == ["new.txt"] }
        let late = Date.now.timeIntervalSince(noticed)
        let size = (try FileManager.default.attributesOfItem(atPath: b.box.place.appendingPathComponent("Index.noindex/recall.sqlite").path)[.size] as! Int) >> 20
        var u = rusage_info_v2(); _ = withUnsafeMutablePointer(to: &u) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) } }
        print("BIG \(count) files: read \(Int(read.timeIntervalSince(begin))) s, meaning \(Int(learned.timeIntervalSince(read))) s, first search \(first), others \(all.map { ($0 * 1000).rounded() }) ms, like \(like), new file after \(late) s, index \(size) MB, memory \(u.ri_phys_footprint >> 20) MB")
        #expect(all.max()! < 1)
    }
}
