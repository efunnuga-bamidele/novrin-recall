import Foundation
import SQLite3

/// How far a file is.
public enum State: Int64, Sendable { case waiting = 0, reading, read, partly, failed, leftOut }

/// How many files there are, and how far they are.
public struct FileCount: Equatable, Sendable { public internal(set) var all = 0, waiting = 0, read = 0, failed = 0, leftOut = 0 }

/// A file that is not in the index, or only in part.
public struct Unread: Identifiable, Equatable, Sendable { public let id: Int64, folder, path, name, reason: String, isPartly, isLeftOut: Bool }

/// The index on the disk. Everything in it can be made anew from the files.
final class Store: @unchecked Sendable {
    /// Raised when the index is built another way; an older one is then made anew.
    static let version = "1"
    let folder: URL
    private var file: URL { folder.appendingPathComponent("recall.sqlite") }
    private let writing = NSLock(), looking = NSLock()
    private var db: Database?, second: Database?
    /// Told after a change, so that what is held in memory follows.
    let matrix = Matrix()
    /// Something was deleted since the disk was last tidied.
    private(set) var isUntidy = false, needsRebuild = false
    /// A folder was taken out and the database not written anew since; also known after a crash.
    private(set) var hasPurged = false

    init(folder: URL) { self.folder = folder }

    /// True when an index was there but could not be used, and an empty one took its place.
    func open() throws -> Bool {
        try looking.withLock { try writing.withLock {
            do { try openBoth(); return false } catch let f as Database.Fault where f.isDamage || f.code == SQLITE_ERROR || f.code == -1 {
                try erase()
                try openBoth()
                return true
            }
        } }
    }
    private func openBoth() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
        // Made by the app itself, so that nobody else can read it even for a moment
        let f = Darwin.open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard f >= 0 else { throw Trouble("The index cannot be opened: \(String(cString: strerror(errno)))") }
        fchmod(f, 0o600)
        Darwin.close(f)
        let d = try Database(file)
        db = d
        live.withLock { inUse = d }
        try d.run("pragma journal_mode=wal"); try d.run("pragma synchronous=normal"); try d.run("pragma secure_delete=on"); try d.run("pragma foreign_keys=on"); try d.run("pragma cache_size=-32000")
        try d.run("create table if not exists meta(key text primary key, value text) without rowid")
        if let v = try d.string("select value from meta where key='version'"), v != Self.version { throw Database.Fault(code: -1, text: "older") }
        if try d.string("select value from meta where key='clean'") == "0", try d.string("pragma quick_check(1)") != "ok" { throw Database.Fault(code: SQLITE_CORRUPT, text: "damaged") }
        try d.whole {
            try d.run("create table if not exists files(id integer primary key, folder text not null, path text not null, name text not null, kind text not null, size integer, changed integer, device integer, number integer, state integer not null, reason text, pages integer default 0, tries integer default 0, unique(folder,path))")
            try d.run("create index if not exists files_state on files(state)")
            try d.run("create index if not exists files_next on files((kind='picture'), changed desc) where state<=1")
            try d.run("create table if not exists passages(id integer primary key, file integer not null references files(id), seq integer not null, page integer, label text, text text not null, lang text, vec blob)")
            try d.run("create index if not exists passages_file on passages(file)")
            try d.run("create index if not exists passages_open on passages(lang) where vec is null")
            try d.run("create virtual table if not exists words using fts5(body, content='', tokenize='porter ascii')")
            try d.run("insert or replace into meta values('version',?)", [.text(Self.version)])
            try d.run("insert or replace into meta values('clean','0')")
            // How letters are folded can change with macOS
            let system = ProcessInfo.processInfo.operatingSystemVersionString
            let old = try d.string("select value from meta where key='system'")
            needsRebuild = old != nil && old != system
            // An older one is only replaced once the word lists were made anew
            if !needsRebuild { try d.run("insert or replace into meta values('system',?)", [.text(system)]) }
        }
        hasPurged = try d.string("select value from meta where key='purged'") == "1"
        // After a crash the write-ahead file can still hold what was deleted
        isUntidy = true
        // Takes entries out of the word lists for good, instead of only marking them
        try? d.run("insert into words(words, rank) values('secure-delete', 1)")
        second = try Database(file, readOnly: true)
        matrix.clear()
    }
    private let live = NSLock()
    private var inUse: Database?
    /// Breaks off what the index is doing, from any thread. What was not finished is as it was before.
    func interrupt() { live.withLock { inUse?.interrupt() } }
    private func letGo() { live.withLock { inUse = nil } }
    private func erase() throws {
        letGo()
        second?.close(); db?.close()
        (second, db) = (nil, nil)
        matrix.clear()
        for end in ["", "-wal", "-shm", "-journal"] { let u = URL(fileURLWithPath: file.path + end); if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) } }
    }
    /// Throws the whole index away and begins an empty one.
    func remake() throws { try looking.withLock { try writing.withLock { try erase(); try openBoth(); isUntidy = false } } }
    /// Leaves nothing on the disk.
    func destroy() throws { try looking.withLock { try writing.withLock { try erase(); isUntidy = false } } }
    func close() { looking.withLock { writing.withLock { letGo(); _ = try? db?.run("insert or replace into meta values('clean','1')"); second?.close(); db?.close(); (second, db) = (nil, nil) } } }

    private static let closed = Trouble("The index is closed.")
    func write<T>(_ body: (Database) throws -> T) throws -> T { try writing.withLock { guard let db else { throw Self.closed }; return try body(db) } }
    /// On a connection of its own: a search does not wait for the index being built.
    func look<T>(_ body: (Database) throws -> T) throws -> T { try looking.withLock { guard let second else { throw Self.closed }; return try body(second) } }

    // MARK: Files

    private func forget(_ d: Database, passagesOf file: Int64) throws {
        var all: [(Int64, String)] = []
        try d.query("select id, text from passages where file=?", [.int(file)]) { all.append(($0.int(0), $0.text(1))) }
        for (id, t) in all { try d.run("insert into words(words, rowid, body) values('delete',?,?)", [.int(id), .text(Words.index(t))]) }
        if !all.isEmpty { try d.run("delete from passages where file=?", [.int(file)]); isUntidy = true }
    }

    /// Makes the list of files agree with what stands in the folder now. `starts` are the places that were listed.
    func apply(_ l: Walker.Listing, folder: String, starts: [String]) throws {
        struct Known { let id: Int64, x: Found, state: State }
        func isBeneath(_ p: String, _ top: String) -> Bool { top.isEmpty || p == top || p.hasPrefix(top + "/") }
        var gone: [Int64] = []
        try write { d in
            try d.whole {
                var known: [String: Known] = [:]
                try d.query("select id,path,size,changed,device,number,state,reason from files where folder=?", [.text(folder)]) { r in
                    let p = r.text(1)
                    guard starts.contains(where: { isBeneath(p, $0) }) else { return }
                    let s = State(rawValue: r.int(6)) ?? .waiting
                    known[p] = Known(id: r.int(0), x: Found(path: p, size: r.int(2), changed: r.int(3), device: r.int(4), number: r.int(5), refusal: s == .leftOut && r.optional(7) != Reason.key ? r.optional(7) : nil), state: s)
                }
                let here = Set(l.files.map(\.path))
                // Only what was looked for and not found is gone
                var missing = l.isWhole ? known.values.filter { k in !here.contains(k.x.path) && !l.closed.contains { isBeneath(k.x.path, $0) } } : []
                struct Mark: Hashable { let number, size, changed: Int64 }
                var movable = Dictionary(missing.map { (Mark(number: $0.x.number, size: $0.x.size, changed: $0.x.changed), $0) }) { a, _ in a }
                func leaveOut(_ id: Int64, _ x: Found) throws {
                    try forget(d, passagesOf: id)
                    try d.run("update files set size=?,changed=?,device=?,number=?,state=?,reason=?,pages=0,tries=0 where id=?", [.int(x.size), .int(x.changed), .int(x.device), .int(x.number), .int(State.leftOut.rawValue), .text(x.refusal!), .int(id)])
                    gone.append(id)
                }
                for x in l.files {
                    if let k = known[x.path] {
                        if k.x.size == x.size, k.x.changed == x.changed, k.x.number == x.number, k.x.refusal == x.refusal { continue }
                        // Moved to iCloud by macOS, but still what was read
                        if x.refusal == Reason.cloud, [.read, .partly].contains(k.state), k.x.size == x.size, k.x.changed == x.changed, k.x.number == x.number { continue }
                        if x.refusal != nil { try leaveOut(k.id, x); continue }
                        try d.run("update files set size=?,changed=?,device=?,number=?,state=0,reason=null,tries=0 where id=?", [.int(x.size), .int(x.changed), .int(x.device), .int(x.number), .int(k.id)])
                    } else if let k = movable.removeValue(forKey: Mark(number: x.number, size: x.size, changed: x.changed)) {
                        missing.removeAll { $0.id == k.id }
                        let isKept = x.refusal == Reason.cloud && [.read, .partly].contains(k.state)
                        let isSame = (k.x.path as NSString).lastPathComponent == x.name && (k.x.refusal == x.refusal || isKept)
                        try d.run("update files set path=?,name=?,kind=?,device=?\(isSame ? "" : ",state=0,reason=null,tries=0") where id=?", [.text(x.path), .text(x.name), .text(Kind(name: x.name)!.rawValue), .int(x.device), .int(k.id)])
                        if x.refusal != nil, !(isSame && isKept) { try leaveOut(k.id, x) }
                    } else {
                        try d.run("insert into files(folder,path,name,kind,size,changed,device,number,state,reason) values(?,?,?,?,?,?,?,?,?,?)", [.text(folder), .text(x.path), .text(x.name), .text(Kind(name: x.name)!.rawValue), .int(x.size), .int(x.changed), .int(x.device), .int(x.number), .int((x.refusal == nil ? State.waiting : .leftOut).rawValue), x.refusal.map { .text($0) } ?? .null])
                    }
                }
                for k in missing { try forget(d, passagesOf: k.id); try d.run("delete from files where id=?", [.int(k.id)]); gone.append(k.id); isUntidy = true }
            }
        }
        matrix.remove(files: Set(gone))
    }

    struct Next { let id: Int64, folder: String, x: Found, tries: Int64 }
    /// The next file to read: new ones first, pictures last because they take longest. Marked as being read before anything is done with it.
    func next(folders: [String], held: Set<Int64> = [], pictures: Bool = true) throws -> Next? {
        guard !folders.isEmpty else { return nil }
        return try write { d in
            var n: Next?
            try d.query("select id,folder,path,size,changed,device,number,tries from files where state<=1 and folder in (\(folders.map { _ in "?" }.joined(separator: ","))) \(held.isEmpty ? "" : "and id not in (\(held.map(String.init).joined(separator: ",")))") \(pictures ? "" : "and kind<>'picture'") order by (kind='picture'), changed desc limit 1", folders.map { .text($0) }) { r in
                n = Next(id: r.int(0), folder: r.text(1), x: Found(path: r.text(2), size: r.int(3), changed: r.int(4), device: r.int(5), number: r.int(6)), tries: r.int(7))
            }
            if let n { try d.run("update files set state=1, tries=tries+1 where id=?", [.int(n.id)]) }
            return n
        }
    }
    /// Not its fault: the file is read later.
    func postpone(_ id: Int64, counts: Bool = false) throws { try write { try $0.run("update files set state=0\(counts ? "" : ", tries=max(0,tries-1)") where id=?", [.int(id)]) } }
    func entry(_ id: Int64) throws -> (folder: String, x: Found)? {
        try look { d in
            var out: (String, Found)?
            try d.query("select folder,path,size,changed,device,number from files where id=? and state<>5", [.int(id)]) { r in out = (r.text(0), Found(path: r.text(1), size: r.int(2), changed: r.int(3), device: r.int(4), number: r.int(5))) }
            return out
        }
    }
    func unread(_ limit: Int) throws -> [Unread] {
        try look { d in
            var out: [Unread] = []
            try d.query("select id,folder,path,name,reason,state from files where state>=3 order by state=5, name collate nocase limit \(limit)") { r in out.append(Unread(id: r.int(0), folder: r.text(1), path: r.text(2), name: r.text(3), reason: r.text(4), isPartly: r.int(5) == State.partly.rawValue, isLeftOut: r.int(5) == State.leftOut.rawValue)) }
            return out
        }
    }
    func fail(_ n: Next, _ reason: String, leftOut: Bool = false) throws {
        try write { d in
            try d.whole {
                try forget(d, passagesOf: n.id)
                // The name can still be found
                if !leftOut { try put(d, file: n.id, seq: 0, page: 0, label: nil, text: Words.title(n.x.name), lang: nil) }
                try d.run("update files set state=?,reason=?,pages=0 where id=?", [.int((leftOut ? State.leftOut : .failed).rawValue), .text(reason), .int(n.id)])
            }
        }
        matrix.remove(files: [n.id])
    }
    private func put(_ d: Database, file: Int64, seq: Int, page: Int, label: String?, text: String, lang: String?) throws {
        try d.run("insert into passages(file,seq,page,label,text,lang) values(?,?,?,?,?,?)", [.int(file), .int(Int64(seq)), .int(Int64(page)), label.map { .text($0) } ?? .null, .text(text), lang.map { .text($0) } ?? .null])
        try d.run("insert into words(rowid, body) values(?,?)", [.int(d.newRow), .text(Words.index(text))])
    }
    /// The file is in the index as it was, or as it is now, never in between.
    func keep(_ n: Next, _ pages: [Page], note: String?) throws {
        var all: [(page: Page, text: String)] = []
        for p in pages { for t in Words.passages(p.text) { all.append((p, t)) } }
        let langs = Meaning.languages(all.map(\.text))
        try write { d in
            try d.whole {
                try forget(d, passagesOf: n.id)
                try put(d, file: n.id, seq: 0, page: 0, label: nil, text: Words.title(n.x.name), lang: nil)
                for (k, x) in all.enumerated() { try put(d, file: n.id, seq: k + 1, page: x.page.number, label: x.page.label, text: x.text, lang: langs[k]) }
                try d.run("update files set state=?,reason=?,pages=? where id=?", [.int((note == nil ? State.read : .partly).rawValue), note.map { .text($0) } ?? .null, .int(Int64(pages.map(\.number).max() ?? 0)), .int(n.id)])
            }
        }
        matrix.remove(files: [n.id])
    }

    // MARK: Meaning

    struct Bare { let id: Int64, file: Int64, text: String, lang: String, name: String }
    func withoutVector(_ langs: [String], _ limit: Int) throws -> [Bare] {
        guard !langs.isEmpty else { return [] }
        return try write { d in
            var out: [Bare] = []
            try d.query("select p.id,p.file,p.text,p.lang,f.name from passages p join files f on f.id=p.file where p.vec is null and p.lang in (\(langs.map { _ in "?" }.joined(separator: ","))) limit \(limit)", langs.map { .text($0) }) { out.append(Bare(id: $0.int(0), file: $0.int(1), text: $0.text(2), lang: $0.text(3), name: $0.text(4))) }
            return out
        }
    }
    func keep(_ v: [(Bare, [Int8])]) throws {
        try write { d in
            var kept: [(id: Int64, file: Int64, lang: String, vector: [Int8])] = []
            try d.whole { for (b, x) in v { try d.run("update passages set vec=? where id=? and file=?", [.blob(x.map { UInt8(bitPattern: $0) }), .int(b.id), .int(b.file)]); if d.changes > 0 { kept.append((b.id, b.file, b.lang, x)) } } }
            // Still under the lock: a file taken out meanwhile must not come back into memory
            matrix.add(kept)
        }
    }
    func note(_ key: String) throws -> String? { try write { try $0.string("select value from meta where key=?", [.text(key)]) } }
    func note(_ key: String, _ value: String) throws { try write { try $0.run("insert or replace into meta values(?,?)", [.text(key), .text(value)]) } }
    /// Texts of a file whose meaning is still to be worked out.
    func isOpen(_ file: Int64, _ langs: [String]) throws -> Bool { langs.isEmpty ? false : try look { try $0.number("select count(*) from files where id=? and state<=1", [.int(file)]) + $0.number("select count(*) from passages where file=? and vec is null and lang in (\(langs.map { _ in "?" }.joined(separator: ",")))", [.int(file)] + langs.map { .text($0) }) > 0 } }
    /// macOS brought another model: what was worked out with the old one is of no use.
    func checkModels(_ now: String) throws {
        try write { d in
            guard try d.string("select value from meta where key='models'") != now else { return }
            try d.whole { try d.run("update passages set vec=null where vec is not null"); try d.run("insert or replace into meta values('models',?)", [.text(now)]); try d.run("delete from meta where key='centres'") }
            matrix.clear()
        }
    }
    func loadMatrix() throws {
        guard !matrix.isLoaded else { return }
        try write { d in
            guard !matrix.isLoaded else { return }
            var part: [(Int64, Int64, String, [Int8])] = []
            matrix.clear()
            try d.query("select id,file,lang,vec from passages where vec is not null") { r in
                part.append((r.int(0), r.int(1), r.text(2), r.blob(3).map { Int8(bitPattern: $0) }))
                if part.count == 4_096 { matrix.add(part, isLoading: true); part = [] }
            }
            matrix.add(part, isLoading: true)
            matrix.isLoaded = true
        }
    }

    // MARK: Deleting and tidying

    /// Folders that are in the index but not in the list any more.
    func strangers(_ folders: [String]) throws -> [String] {
        try write { d in var out: [String] = []; try d.query("select distinct folder from files") { let f = $0.text(0); if !folders.contains(f) { out.append(f) } }; return out }
    }
    /// Takes a piece of a folder out. True when nothing is left of it.
    func purge(_ folder: String, limit: Int = 200) throws -> Bool {
        var ids: [Int64] = []
        try write { d in
            try d.query("select id from files where folder=? limit \(limit)", [.text(folder)]) { ids.append($0.int(0)) }
            guard !ids.isEmpty else { return }
            try d.whole { for id in ids { try forget(d, passagesOf: id); try d.run("delete from files where id=?", [.int(id)]) }; try d.run("insert or replace into meta values('purged','1')"); (isUntidy, hasPurged) = (true, true) }
        }
        matrix.remove(files: Set(ids))
        return ids.count < limit
    }
    /// Lets nothing of what was deleted stay on the disk. `whole` writes the database anew.
    func tidy(whole: Bool) throws {
        try write { d in
            if whole || sqlite3_libversion_number() < 3_042_000 { try d.run("insert into words(words) values('optimize')") }
            if whole { try d.run("vacuum"); try d.run("insert or replace into meta values('purged','0')"); hasPurged = false }
            var isBusy: Int64 = 0
            try d.query("pragma wal_checkpoint(truncate)") { isBusy = $0.int(0) }
            if isBusy == 0 { isUntidy = false }
        }
    }
    /// The word lists from the texts, after macOS changed.
    func rebuildWords() throws {
        try write { d in
            try d.whole {
                try d.run("insert into words(words) values('delete-all')")
                var ids: [Int64] = []
                try d.query("select id from passages") { ids.append($0.int(0)) }
                for id in ids { if let t = try d.string("select text from passages where id=?", [.int(id)]) { try d.run("insert into words(rowid, body) values(?,?)", [.int(id), .text(Words.index(t))]) } }
                try d.run("insert or replace into meta values('system',?)", [.text(ProcessInfo.processInfo.operatingSystemVersionString)])
            }
            needsRebuild = false
        }
    }
    /// Files that failed for a reason that may have passed.
    func retry(_ reasons: [String]) throws { for r in reasons { try write { try $0.run("update files set state=0,tries=0,reason=null where state=4 and reason=?", [.text(r)]) } } }

    // MARK: Numbers

    typealias Count = FileCount
    func counts() throws -> [String: Count] {
        try look { d in
            var out: [String: Count] = [:]
            try d.query("select folder,state,count(*) from files group by folder,state") { r in
                let n = Int(r.int(2))
                var c = out[r.text(0)] ?? Count()
                c.all += n
                switch State(rawValue: r.int(1)) ?? .waiting { case .waiting, .reading: c.waiting += n; case .read, .partly: c.read += n; case .failed: c.failed += n; case .leftOut: c.leftOut += n }
                out[r.text(0)] = c
            }
            return out
        }
    }
    func openVectors(_ langs: [String]) throws -> Int { langs.isEmpty ? 0 : Int(try look { try $0.number("select count(*) from passages where vec is null and lang in (\(langs.map { _ in "?" }.joined(separator: ",")))", langs.map { .text($0) }) }) }
    /// Passages in each language.
    func languages() throws -> [String: Int] { try look { d in var out: [String: Int] = [:]; try d.query("select lang,count(*) from passages where lang is not null group by lang") { out[$0.text(0)] = Int($0.int(1)) }; return out } }
}
