import Foundation
import Testing
@testable import RecallCore

/// An engine on the invented folder of a sandbox.
final class Bed {
    let box: Sandbox, engine: Engine
    final class Notes: @unchecked Sendable { let turn = NSLock(); var last = Status(), all: [Status.Doing] = []; func add(_ s: Status) { turn.withLock { last = s; all.append(s.doing) } } }
    let notes = Notes()
    init(_ box: Sandbox = Sandbox(), place: URL? = nil, onBattery: Bool = false, program: URL = program) {
        self.box = box
        engine = Engine(place: place ?? box.place, program: program, power: { (onBattery, false, false) })
        engine.gap = 0.05
    }
    func start() throws { #expect(try engine.claim()); let n = notes; engine.start { n.add($0) } }
    deinit { engine.stop() }
    @discardableResult func until(_ what: String, _ seconds: Double = 60, _ body: () throws -> Bool) rethrows -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date.now < end { if try body() { return true }; usleep(30_000) }
        Issue.record("Not in time: \(what). \(notes.turn.withLock { "\(notes.last)" })")
        return false
    }
    func rest(_ seconds: Double = 60) { engine.lookAgain(); until("rest", seconds) { engine.isAtRest } }
    func names(_ q: String) -> [String] { ((try? engine.search(q))?.hits ?? []).filter(\.hasWords).map(\.name).sorted() }
}
/// Every byte the app keeps.
func holds(_ place: URL, _ marker: String) -> [String] {
    let all = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)!.allObjects as! [URL]
    return all.filter { (try? Data(contentsOf: $0))?.range(of: Data(marker.utf8)) != nil }.map(\.lastPathComponent)
}

@Suite(.serialized) struct EngineTests {
    @Test func followsWhatHappensInAFolder() throws {
        let b = Bed()
        b.box.write("one.txt", "The zebrafinch sings in the morning.")
        b.box.write("sub/two.md", "# Walrus\nA walruskeeper needs warm gloves.")
        let before = try FileManager.default.attributesOfItem(atPath: b.box.docs.appendingPathComponent("one.txt").path)
        var s = stat(); lstat(b.box.docs.appendingPathComponent("one.txt").path, &s)
        let times = [s.st_atimespec.tv_sec, s.st_atimespec.tv_nsec, s.st_mtimespec.tv_nsec, s.st_ctimespec.tv_nsec]
        try b.start()
        usleep(300_000)
        #expect(try b.engine.search("zebrafinch").hits.isEmpty)
        try b.engine.add(b.box.docs)
        b.until("found") { b.names("zebrafinch") == ["one.txt"] && b.names("walruskeeper") == ["two.md"] }
        // Nothing about the file is different
        lstat(b.box.docs.appendingPathComponent("one.txt").path, &s)
        #expect(times == [s.st_atimespec.tv_sec, s.st_atimespec.tv_nsec, s.st_mtimespec.tv_nsec, s.st_ctimespec.tv_nsec])
        #expect(try FileManager.default.attributesOfItem(atPath: b.box.docs.appendingPathComponent("one.txt").path)[.modificationDate] as? Date == before[.modificationDate] as? Date)
        // By itself, without being told
        b.box.write("three.txt", "A new pangolinhouse was built.")
        b.box.write("one.txt", "Now it is about a quokkagarden.")
        b.until("noticed") { b.names("pangolinhouse") == ["three.txt"] && b.names("quokkagarden") == ["one.txt"] && b.names("zebrafinch").isEmpty }
        // Moved: found in the new place, and not read again
        try FileManager.default.moveItem(at: b.box.docs.appendingPathComponent("sub"), to: b.box.docs.appendingPathComponent("other"))
        b.until("moved") { (try? b.engine.search("walruskeeper").hits.first?.path) == "other/two.md" }
        try FileManager.default.removeItem(at: b.box.docs.appendingPathComponent("three.txt"))
        b.until("deleted") { b.names("pangolinhouse").isEmpty }
        b.rest()
        // What a file once said is gone from the disk too
        for w in ["zebrafinch", "pangolinhouse"] { #expect(holds(b.box.place, w) == [], "\(w)") }
    }
    /// For Swift a slash and an accent after it are one letter.
    @Test func namesThatBeginWithAnAccentAreFollowed() throws {
        let b = Bed()
        b.box.write("dir/\u{301}abc.txt", "The zebrafinch sings.")
        b.box.write("dir/\u{301}sub/one.txt", "The okapicode is here.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        #expect(b.names("zebrafinch").count == 1 && b.names("okapicode") == ["one.txt"])
        b.box.write("dir/other.txt", "The walruskeeper is here.")
        b.box.write("dir/\u{301}sub/two.txt", "The narwhalcode is here.")
        b.until("noticed", 20) { b.names("walruskeeper") == ["other.txt"] && b.names("narwhalcode") == ["two.txt"] }
        #expect(unlink(b.box.docs.path + "/dir/\u{301}abc.txt") == 0)
        b.until("gone", 20) { b.names("zebrafinch").isEmpty }
        b.until("rest", 20) { b.engine.isAtRest }
        #expect(holds(b.box.place, "zebrafinch") == [] && b.notes.turn.withLock { b.notes.last.trouble == nil })
        #expect(Paths.parts("a/\u{301}b/c").count == 3 && Paths.isHidden(".\u{301}env"))
    }
    @Test func aPauseWhileListingCostsNoPower() throws {
        let b = Bed()
        for n in 0..<3_000 { b.box.write("d\(n / 100)/\(n).xyz", "x") }
        b.box.write("a.txt", "The zebrafinch sings.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.until("listing", 10) { b.notes.turn.withLock { b.notes.last.doing == .listing } }
        var s = b.engine.setting
        s.isPaused = true
        try b.engine.set(s)
        usleep(1_500_000)
        func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        let before = used()
        usleep(3_000_000)
        #expect(used() - before < 0.6)
        s.isPaused = false
        try b.engine.set(s)
        b.until("read") { b.names("zebrafinch") == ["a.txt"] }
    }
    @Test func aFileThatChangesAllTheTimeHasToWait() throws {
        let b = Bed()
        b.box.write("busy.log", "round 0")
        try b.start()
        try b.engine.add(b.box.docs)
        for n in 1...8 { b.box.write("busy.log", "round \(n) " + String(repeating: "x", count: n)); usleep(100_000); b.rest(20) }
        // Still there with what was read before, and others are read at once
        #expect(b.notes.turn.withLock { b.notes.all.filter { $0 == .reading("busy.log") }.count } <= 4)
        #expect(try b.engine.store.counts().values.first?.waiting == 1)
        b.box.write("new.txt", "The walruskeeper is here.")
        b.until("others", 15) { b.names("walruskeeper") == ["new.txt"] }
    }
    @Test func foldersInsideAProfileCannotBePicked() throws {
        let b = Bed()
        b.box.write("Backup/Firefox/x.default/cookies.sqlite", "x")
        b.box.write("Backup/Firefox/x.default/storage/a.txt", "x")
        try b.start()
        for p in ["Backup/Firefox/x.default", "Backup/Firefox/x.default/storage"] { #expect(throws: (any Error).self) { try b.engine.add(b.box.docs.appendingPathComponent(p)) } }
        #expect(throws: Never.self) { try b.engine.add(b.box.docs.appendingPathComponent("Backup")) }
        for p in ["/Users/x/Library/Mobile Documents/com~apple~CloudDocs", "/Users/x/Library/CloudStorage/Y"] { #expect(Rules.refusal(p, home: "/Users/x")?.contains("cloud") == true) }
    }
    @Test func whatHappensDuringThePauseIsNoticedAfterIt() throws {
        let b = Bed()
        b.box.write("a.txt", "The zebrafinch sings.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        var s = b.engine.setting
        s.isPaused = true
        try b.engine.set(s)
        b.until("paused") { b.notes.turn.withLock { b.notes.last.doing == .waiting("Paused") } }
        // Long enough that the news of macOS about it are gone too
        try FileManager.default.removeItem(at: b.box.docs.appendingPathComponent("a.txt"))
        b.box.write("b.txt", "The walruskeeper is here.")
        usleep(3_500_000)
        s.isPaused = false
        try b.engine.set(s)
        b.until("noticed", 15) { b.names("zebrafinch").isEmpty && b.names("walruskeeper") == ["b.txt"] }
        b.until("rest", 15) { b.engine.isAtRest }
        #expect(holds(b.box.place, "zebrafinch") == [])
    }
    @Test func deletingEverythingIsTriedUntilItWorks() throws {
        let b = Bed()
        b.box.write("a.txt", "The zebrafinch sings.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        let place = b.box.place.appendingPathComponent("Index.noindex").path
        chmod(place, 0o500)
        try b.engine.deleteEverything()
        b.until("told") { b.notes.turn.withLock { b.notes.last.trouble != nil } }
        #expect(holds(b.box.place, "zebrafinch") != [])
        chmod(place, 0o700)
        b.until("deleted", 25) { holds(b.box.place, "zebrafinch") == [] }
        // And the app can be used again
        try b.engine.add(b.box.docs)
        b.until("read again") { b.names("zebrafinch") == ["a.txt"] }
    }
    @Test func aBrokenHelperBlamesNoFile() throws {
        let b = Bed(program: URL(fileURLWithPath: "/usr/bin/false"))
        b.box.write("one.txt", "The zebrafinch sings.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.until("told") { b.notes.turn.withLock { b.notes.last.trouble?.contains("does not start") == true } }
        #expect(try b.engine.unread().isEmpty)
        #expect(try b.engine.store.counts().values.first.map { $0.waiting == 1 && $0.failed == 0 } == true)
        b.engine.stop()
        // With a sound one the same index goes on
        let again = Bed(b.box)
        try again.start()
        again.until("read") { again.names("zebrafinch") == ["one.txt"] }
    }
    @Test func aNameThatLooksSecretIsForgotten() throws {
        let b = Bed()
        b.box.write("list.txt", "The okapicode is in here.")
        b.box.write("letters/a.txt", "The narwhalcode is in here.")
        b.box.write("key.txt", "-----BEGIN OPENSSH PRIVATE KEY-----\naxolotlcode\n-----END OPENSSH PRIVATE KEY-----")
        b.box.write(".env", "PLATYPUSCODE=1")
        b.box.write("my passwords.txt", "ibexcode")
        b.box.write("wallet/x.txt", "tapircode")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        #expect(b.names("okapicode") == ["list.txt"] && b.names("narwhalcode") == ["a.txt"])
        for w in ["axolotlcode", "platypuscode", "PLATYPUSCODE", "ibexcode", "tapircode"] { #expect(holds(b.box.place, w) == [], "\(w)") }
        #expect(Set(try b.engine.unread().filter(\.isLeftOut).map(\.name)) == ["key.txt", "my passwords.txt"])
        try FileManager.default.moveItem(at: b.box.docs.appendingPathComponent("list.txt"), to: b.box.docs.appendingPathComponent("passwords.txt"))
        try FileManager.default.moveItem(at: b.box.docs.appendingPathComponent("letters"), to: b.box.docs.appendingPathComponent("Credentials"))
        b.rest()
        for w in ["okapicode", "narwhalcode"] { #expect(b.names(w).isEmpty); #expect(holds(b.box.place, w) == [], "\(w)") }
    }
    @Test func nothingStaysOfAFolderTakenOut() throws {
        let b = Bed()
        for n in 0..<40 { b.box.write("a/n\(n).txt", "Invented gnuletter number \(n) about the lemurfair in the harbour town and its boats.") }
        b.box.write("b/keep.txt", "The stoatmarket stays.")
        try b.start()
        let a = try b.engine.add(b.box.docs.appendingPathComponent("a"))
        try b.engine.add(b.box.docs.appendingPathComponent("b"))
        b.rest()
        #expect(try b.engine.search("lemurfair").hits.count > 5)
        #expect(holds(b.box.place, "lemurfair") != [])
        try b.engine.remove(a.id)
        // At once, before anything is deleted
        #expect(b.names("lemurfair").isEmpty)
        b.rest()
        for w in ["lemurfair", "gnuletter", "n17.txt", a.id, "docs/a"] { #expect(holds(b.box.place, w) == [], "\(w)") }
        #expect(b.names("stoatmarket") == ["keep.txt"])
        try b.engine.deleteEverything()
        b.rest()
        for w in ["stoatmarket", "keep.txt"] { #expect(holds(b.box.place, w) == [], "\(w)") }
        #expect(FileManager.default.fileExists(atPath: b.box.docs.appendingPathComponent("a/n3.txt").path))
    }
    /// Taken out, and the app ended before it got to deleting.
    @Test func deletingGoesOnAfterARestart() throws {
        let box = Sandbox()
        box.write("a.txt", "The heronbook is old.")
        do { let b = Bed(box); try b.start(); try b.engine.add(box.docs); b.rest() }
        #expect(holds(box.place, "heronbook") != [])
        try Data("[]".utf8).write(to: box.place.appendingPathComponent("folders.json"))
        let b = Bed(box, onBattery: true)
        try b.start()
        b.until("deleted") { holds(box.place, "heronbook") == [] }
        // And when it ended between deleting and writing the database anew
        #expect(try b.engine.store.write { try $0.string("select value from meta where key='purged'") } == "0")
    }
    @Test func survivesACrashAtAnyMoment() throws {
        let box = Sandbox()
        for n in 0..<60 { box.write("n\(n).txt", "Page \(n) tells of the badgertrain. " + String(repeating: "Wagon \(n) rolls on. ", count: 60)) }
        var copies: [URL] = []
        do {
            let b = Bed(box)
            try b.start()
            try b.engine.add(box.docs)
            for k in 0..<4 {
                b.until("some") { (try? b.engine.store.counts().values.first?.read ?? 0) ?? 0 >= k * 14 + 1 }
                let c = box.url.appendingPathComponent("copy\(k)")
                try FileManager.default.copyItem(at: box.place, to: c)
                copies.append(c)
            }
        }
        for c in copies {
            let b = Bed(box, place: c)
            try b.start()
            b.rest()
            let n = try b.engine.store.counts().values.first
            #expect(n?.read == 60 && n?.all == 60)
            #expect(try b.engine.store.write { try $0.number("select count(*) from passages where text like '%badgertrain%'") } == 60)
            #expect(try b.engine.store.write { try $0.string("pragma integrity_check") } == "ok")
            #expect(b.names("badgertrain").count > 5)
        }
    }
    @Test func aDamagedIndexIsMadeAnew() throws {
        let box = Sandbox()
        for n in 0..<30 { box.write("n\(n).txt", "Page \(n) tells of the ferretboat. " + String(repeating: "Sail \(n) is white. ", count: 100)) }
        do { let b = Bed(box); try b.start(); try b.engine.add(box.docs); b.rest() }
        let file = box.place.appendingPathComponent("Index.noindex/recall.sqlite")
        var d = try Data(contentsOf: file)
        for whole in [true, false] {
            if whole { d = Data(repeating: 7, count: d.count) } else { d = try Data(contentsOf: file); d.replaceSubrange(4_096..<min(d.count, 80_000), with: Data(repeating: 9, count: min(d.count, 80_000) - 4_096)) }
            try d.write(to: file)
            let b = Bed(box)
            try b.start()
            b.rest()
            b.until("anew") { b.names("ferretboat").count > 5 && b.engine.isAtRest }
            #expect(try b.engine.store.counts().values.first?.read == 30)
            #expect(b.notes.turn.withLock { b.notes.last.news } != nil)
            try b.engine.makeAnew()
            b.rest()
            #expect(try b.engine.store.counts().values.first?.read == 30)
        }
    }
    /// An unplugged disk is not a deleted folder, and another folder in its place is not the picked one.
    @Test func aFolderThatIsAwayKeepsItsTexts() throws {
        let b = Bed()
        b.box.write("disk/a.txt", "The marmotpaper is here.")
        let disk = b.box.docs.appendingPathComponent("disk"), away = b.box.docs.appendingPathComponent("away")
        try b.start()
        let f = try b.engine.add(disk)
        b.rest()
        try FileManager.default.moveItem(at: disk, to: away)
        b.rest()
        #expect(b.names("marmotpaper") == ["a.txt"])
        b.until("said") { b.notes.turn.withLock { b.notes.last.folders.first?.trouble }?.contains("not there") == true }
        b.box.write("disk/b.txt", "A strange skunkpaper.")
        b.rest()
        #expect(b.names("skunkpaper").isEmpty && b.names("marmotpaper") == ["a.txt"])
        b.until("said") { b.notes.turn.withLock { b.notes.last.folders.first?.trouble }?.contains("Another folder") == true }
        // Picked again on purpose
        #expect(try b.engine.add(disk).id == f.id)
        b.rest()
        #expect(b.names("skunkpaper") == ["b.txt"] && b.names("marmotpaper").isEmpty)
    }
    @Test func waitsAndPauses() throws {
        let b = Bed(onBattery: true)
        b.box.write("a.txt", "The lynxsong.")
        try b.start()
        let f = try b.engine.add(b.box.docs)
        b.until("waits") { b.notes.turn.withLock { b.notes.last.doing } == .waiting("Waiting for the power adapter") && b.notes.turn.withLock { b.notes.last.count.waiting } == 1 }
        #expect(b.names("lynxsong").isEmpty)
        var s = b.engine.setting; s.waitsOnBattery = false
        try b.engine.set(s)
        b.until("read") { b.names("lynxsong") == ["a.txt"] }
        try b.engine.pause(f.id, true)
        b.box.write("b.txt", "The lynxdance.")
        Thread.sleep(forTimeInterval: 3)
        #expect(b.names("lynxdance").isEmpty && b.names("lynxsong") == ["a.txt"])
        try b.engine.pause(f.id, false)
        b.until("goes on") { b.names("lynxdance") == ["b.txt"] }
    }
    @Test func badFilesStopNothing() throws {
        let b = Bed()
        b.box.write("a.pdf", Data(repeating: 1, count: 5_000)); b.box.write("b.docx", Data("PK\u{3}\u{4}nonsense".utf8)); b.box.write("c.png", Data([1, 2, 3])); b.box.write("empty.txt", "")
        b.box.write("z.txt", "The dormouseclock ticks.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        #expect(b.names("dormouseclock") == ["z.txt"])
        #expect(Set(try b.engine.unread().map(\.name)).isSuperset(of: ["a.pdf", "b.docx", "c.png"]))
        #expect(try b.engine.unread().allSatisfy { !$0.reason.isEmpty })
    }
    @Test func keepsToItself() throws {
        let b = Bed()
        b.box.write("a.txt", "The voleyard.")
        try b.start()
        try b.engine.add(b.box.docs)
        b.rest()
        for u in FileManager.default.enumerator(at: b.box.place, includingPropertiesForKeys: nil)!.allObjects as! [URL] + [b.box.place] {
            var s = stat(); lstat(u.path, &s)
            #expect(s.st_mode & 0o077 == 0, "\(u.lastPathComponent)")
        }
        #expect(try b.box.place.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Only one app at a time
        #expect(try !Engine(place: b.box.place, program: program).claim())
        // What may not be picked
        for p in [NSHomeDirectory(), "/", "/Users", "/System", NSHomeDirectory() + "/Library"] where FileManager.default.fileExists(atPath: p) && p != NSHomeDirectory() { #expect(throws: Trouble.self) { try b.engine.add(URL(fileURLWithPath: p)) } }
        for p in [b.box.docs, b.box.place, b.box.place.appendingPathComponent("Index.noindex")] { #expect(throws: Trouble.self) { try b.engine.add(p) } }
        b.box.write("in/x.txt", "x")
        #expect(throws: Trouble.self) { try b.engine.add(b.box.docs.appendingPathComponent("in")) }
        #expect(throws: Trouble.self) { try b.engine.add(b.box.docs.deletingLastPathComponent()) }
    }
}

struct WalkerTests {
    @Test func linksNeverLeadOutside() throws {
        let b = Sandbox(), m = FileManager.default
        try m.createDirectory(at: b.url.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Data("secret place".utf8).write(to: b.url.appendingPathComponent("outside/x.txt"))
        b.write("in/a.txt", "a")
        try m.createSymbolicLink(at: b.docs.appendingPathComponent("link"), withDestinationURL: b.url.appendingPathComponent("outside"))
        try m.createSymbolicLink(at: b.docs.appendingPathComponent("link.txt"), withDestinationURL: b.url.appendingPathComponent("outside/x.txt"))
        mkfifo(b.docs.appendingPathComponent("pipe.txt").path, 0o600)
        let id = Walker.identity(b.docs.path)!
        let l = try Walker.list(root: b.docs.path, id)
        #expect(l.files.map(\.path) == ["in/a.txt"])
        #expect(try Walker.list(root: b.docs.path, id, start: "link").files.isEmpty)
        // Swapped for a link after it was listed
        try m.removeItem(at: b.docs.appendingPathComponent("in"))
        try m.createSymbolicLink(at: b.docs.appendingPathComponent("in"), withDestinationURL: b.url.appendingPathComponent("outside"))
        #expect(throws: Walker.Changed.self) { try Walker.read(root: b.docs.path, id, l.files[0]) }
        var x = l.files[0]
        for p in ["../outside/x.txt", "link.txt", "link/x.txt", "pipe.txt"] { x.path = p; #expect(throws: (any Error).self) { try Walker.read(root: b.docs.path, id, x) } }
    }
    @Test func leavesOutWhatIsNotTheUsers() throws {
        let b = Sandbox()
        for p in ["ok.txt", ".hidden/a.txt", ".b.txt", "node_modules/c.txt", "My.app/d.txt", "Photos.photoslibrary/e.jpg", "Profile/f.txt", "Profile/cookies.sqlite", "Mail/Inbox.mbox", "Mail/g.txt", "h.key", "i.pem", "j.xyz", "~$k.docx"] { b.write(p, "x") }
        var hidden = b.write("flag/m.txt", "x").deletingLastPathComponent()
        var v = URLResourceValues(); v.isHidden = true
        try hidden.setResourceValues(v)
        #expect(try Walker.list(root: b.docs.path, Walker.identity(b.docs.path)!).files.map(\.path) == ["ok.txt"])
    }
    /// The way the engine lists after a change: from the changed folder, not from the top.
    @Test func leavesItOutAlsoWhenOnlyThatFolderChanged() throws {
        let b = Sandbox()
        for p in ["ok/a.txt", "Profile/cookies.sqlite", "Profile/storage/f.txt", "Library/Preferences/x.txt", "Library/Other/y.txt", "Old.prefPane/Contents/g.txt", "Some.novrinunknown/h.txt"] { b.write(p, "x") }
        var hidden = b.write("flag/below/m.txt", "x").deletingLastPathComponent().deletingLastPathComponent()
        var v = URLResourceValues(); v.isHidden = true
        try hidden.setResourceValues(v)
        let id = Walker.identity(b.docs.path)!
        for start in ["Profile", "Profile/storage", "Library/Other", "Library/Preferences", "Old.prefPane/Contents", "flag", "flag/below"] { #expect(try Walker.list(root: b.docs.path, id, start: start).files.isEmpty, "\(start)") }
        #expect(try Walker.list(root: b.docs.path, id, start: "ok").files.map(\.path) == ["ok/a.txt"])
        #expect(try Walker.list(root: b.docs.path, id).files.map(\.path) == ["Some.novrinunknown/h.txt", "ok/a.txt"])
        // A folder that was hidden after it was listed is not read either
        var x = try Walker.list(root: b.docs.path, id, start: "ok").files[0]
        x.path = "flag/below/m.txt"
        #expect(throws: (any Error).self) { try Walker.read(root: b.docs.path, id, x) }
    }
    @Test func knowsNamesThatLookSecret() {
        for n in [".env", "prod.env", ".env.local", "id_rsa.txt", "Passwords.xlsx", "myPasswords.txt", "Passwörter 2026.docx", "wallet.txt", "recovery-codes.pdf", "seed phrase.txt", "server.pem", "vault.kdbx", "API Key.txt", "client_secret.txt", "contraseñas.txt", "mots de passe.txt", "パスワード.txt", "PINs.txt", "PIN.txt", "bitwarden_export_2026.csv", "lastpass_export.csv"] { #expect(Rules.looksSecret(n), "\(n)") }
        for n in ["Secretary.docx", "Pinselstriche.pdf", "Keynote notes.pdf", "monkey.txt", "Environment.pdf", "tokenizer notes.md", "invoice.pdf", "Urlaub.txt", "Geheimnisse des Gartens.pdf", "Pin board ideas.txt", "Ten passengers.pdf", "Open passage.txt", "Children passports.pdf", "Last passenger.txt", "Green pass.pdf"] { #expect(!Rules.looksSecret(n), "\(n)") }
    }
    @Test func refusesFoldersOfTheSystem() {
        for p in ["/", "/Users", "/Volumes", "/Library/Fonts", "/System/x", "/Applications", "/Users/x/Library/Mail", "/Users/x/.ssh", "/Users/x/a/.git/b", "/Users/x/Passwords", "/Users/x/A.app"] { #expect(Rules.refusal(p, home: "/Users/x") != nil, "\(p)") }
        for p in ["/Users/x/Documents", "/Volumes/Stick", "/Users/x/Desktop/Library of poems"] { #expect(Rules.refusal(p, home: "/Users/x") == nil, "\(p)") }
    }
}
