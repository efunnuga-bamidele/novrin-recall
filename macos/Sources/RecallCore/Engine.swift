import Foundation
import IOKit.ps

/// A folder the user picked.
public struct Folder: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var path: String
    var identity: Identity
    public var isPaused = false
    public var name: String { (path as NSString).lastPathComponent }
}
public struct Settings: Codable, Equatable, Sendable {
    public var waitsOnBattery = true, isPaused = false
    public init() {}
    public init(from d: any Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); waitsOnBattery = try c.decodeIfPresent(Bool.self, forKey: .waitsOnBattery) ?? true; isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false }
}

public struct Status: Equatable, Sendable {
    public enum Doing: Equatable, Sendable { case starting, resting, listing, reading(String), learning, preparing, deleting, waiting(String) }
    public struct Line: Equatable, Identifiable, Sendable { public var folder: Folder, count: FileCount, trouble: String?, isUnknown: Bool; public var id: String { folder.id } }
    public struct Language: Equatable, Identifiable, Sendable { public var id: String, passages: Int, quality: Quality }
    public enum Quality: Equatable, Sendable { case good, fair, unmeasured, none }
    public var doing = Doing.starting, folders: [Line] = [], languages: [Language] = []
    /// Passages whose meaning is still to be worked out.
    public var open = 0
    public var trouble: String?, news: String?
    public var count: FileCount { folders.reduce(into: FileCount()) { a, l in a.all += l.count.all; a.waiting += l.count.waiting; a.read += l.count.read; a.failed += l.count.failed; a.leftOut += l.count.leftOut } }
    public init() {}
}
/// A piece of the text of a file, with the letters to mark.
public struct Piece: Equatable, Sendable { public var text: String, marks: [Range<Int>], isFound: Bool }
public enum Preview: Equatable, Sendable { case picture(Drawing), text([Piece]) }

/// Keeps the index in step with the picked folders, one file at a time, and answers questions.
public final class Engine: @unchecked Sendable {
    /// Why nothing is read at the moment.
    public typealias Power = @Sendable () -> (isOnBattery: Bool, isSaving: Bool, isHot: Bool)

    public let place: URL
    let store: Store
    // Each its own models: a search does not wait until a long text is worked out
    private let centres: Meaning.Centres, meaning: Meaning, asking: Meaning, finder: Finder, host: ReaderHost, viewer: ReaderHost, readier: ReaderHost, power: Power
    private let turn = NSCondition(), telling = NSLock()
    // Guarded by `turn`
    private var folders: [Folder] = [], settings = Settings(), dirty: [String: Set<String>] = [:], listing: [String: Date] = [:], listed: [(String, Set<String>, Result<Walker.Listing, Walker.Failure>)] = []
    private var troubles: [String: String] = [:], silent: Set<String> = [], known: Set<String> = [], lastListing: [String: Date] = [:]
    private var isStopped = false, wantsRemake = false, wantsPurge = true, isOpen = false, doing = Status.Doing.starting, trouble: String?, news: String?, lastReport = Date.distantPast, wantsRetry = true
    /// What could not be wiped yet, and when it is tried again.
    private var left: String?, wipeAfter = Date.distantPast
    /// When files were read lately. One that changes all the time, such as a log, then has to wait.
    private var reads: [Int64: [Date]] = [:], readsPruned = Date.distantPast
    private enum Recognition { case unknown, preparing, ready, failed }
    private var recognition = Recognition.unknown
    private var report: (@Sendable (Status) -> Void)?
    private var watcher: Watcher?, watched: [String] = []
    // Only for the working thread
    private var held: [Int64: String] = [:], unseen: Set<Int64> = [], restSince: Date?, own: UInt64?
    private var lock: Int32 = -1
    private let ended = DispatchSemaphore(value: 0)
    /// Shorter in tests.
    var gap = 8.0, answerTime = 60.0

    public init(place: URL, program: URL, patience: ReaderHost.Patience = .init(), power: @escaping Power = Engine.powerNow) {
        self.place = place
        store = Store(folder: place.appendingPathComponent("Index.noindex", isDirectory: true))
        centres = Meaning.Centres()
        (meaning, asking) = (Meaning(centres), Meaning(centres))
        finder = Finder(store, asking)
        host = ReaderHost(program: program, quality: .background, patience: patience)
        viewer = ReaderHost(program: program, quality: .userInitiated)
        readier = ReaderHost(program: program, quality: .utility)
        self.power = power
    }
    public static let powerNow: Power = {
        let i = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), kind = i.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }, p = ProcessInfo.processInfo
        return (kind == kIOPSBatteryPowerValue, p.isLowPowerModeEnabled, p.thermalState == .serious || p.thermalState == .critical)
    }

    // MARK: The app's own files

    private var foldersFile: URL { place.appendingPathComponent("folders.json") }
    private var settingsFile: URL { place.appendingPathComponent("settings.json") }
    private func save(_ x: some Encodable, _ to: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let d = try e.encode(x), new = place.appendingPathComponent(".\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: new.path, contents: d, attributes: [.posixPermissions: 0o600]) else { throw Trouble("The folder of the app cannot be written to.") }
        if rename(new.path, to.path) != 0 { let c = errno; unlink(new.path); throw Trouble(String(cString: strerror(c))) }
    }
    /// False when another running app has this folder. Before anything else.
    public func claim() throws -> Bool {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(place.path, 0o700)
        var u = place, v = URLResourceValues()
        v.isExcludedFromBackup = true
        try u.setResourceValues(v)
        let f = open(place.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard f >= 0 else { throw Trouble(String(cString: strerror(errno))) }
        guard flock(f, LOCK_EX | LOCK_NB) == 0 else { close(f); return false }
        lock = f
        return true
    }

    /// Reads the list of folders and begins to work. Nothing of the user is read when the list is empty.
    public func start(_ report: @escaping @Sendable (Status) -> Void) {
        turn.withLock {
            self.report = report
            if let d = try? Data(contentsOf: settingsFile), let s = try? JSONDecoder().decode(Settings.self, from: d) { settings = s }
            if let d = try? Data(contentsOf: foldersFile) {
                if let f = try? JSONDecoder().decode([Folder].self, from: d) { folders = f } else {
                    news = "The list of your folders was damaged. Please pick them again."
                    _ = rename(foldersFile.path, place.appendingPathComponent("folders damaged.json").path)
                }
            }
            for f in folders { dirty[f.id] = [""] }
        }
        let t = Thread { [self] in work(); ended.signal() }
        t.name = "org.novrin.recall.engine"
        t.stackSize = 8 << 20
        t.qualityOfService = .background
        t.start()
    }
    /// Ends the work; what is in the index stays as it is.
    public func stop() {
        turn.withLock { isStopped = true; report = nil; watcher = nil; turn.broadcast() }
        host.stop(); viewer.stop(); readier.stop()
        // The file in hand is put back first, so that it does not count as one that took the app down
        if ended.wait(timeout: .now() + 3) == .success { store.close() } else {
            // Writing the index anew can take long. It is broken off and done at the next start; quitting does not wait for it
            store.interrupt()
            if ended.wait(timeout: .now() + 2) == .success { store.close() }
        }
        if lock >= 0 { close(lock); lock = -1 }
    }

    // MARK: What the user decides

    public var setting: Settings { turn.withLock { settings } }
    public func set(_ s: Settings) throws { try turn.withLock { try save(s, settingsFile); 
            // Nobody watched during the pause: what happened meanwhile is found out by listing everything
            if settings.isPaused, !s.isPaused { for f in folders { dirty[f.id] = [""]; lastListing[f.id] = nil } }
            settings = s; turn.broadcast() }
        if s.isPaused { host.stop() } }

    /// Takes a picked folder into the list. Throws with a reason when it may not be read.
    @discardableResult public func add(_ url: URL) throws -> Folder {
        guard let p = realpath(url.path, nil) else { throw Trouble("The folder cannot be found.") }
        defer { free(p) }
        let real = String(cString: p), home = realpath(NSHomeDirectory(), nil).map { h in defer { free(h) }; return String(cString: h) } ?? NSHomeDirectory()
        if let r = Rules.refusal(real, home: home) { throw Trouble(r) }
        if Rules.isInsideProgramFolder(real, home: home) { throw Trouble("This folder is hidden, or belongs to a browser, a mail program or another program. Novrin Recall does not read those.") }
        var s = stat()
        guard lstat(real, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, let identity = Walker.identity(real) else { throw Trouble("This is not a folder.") }
        if s.st_flags & UInt32(UF_HIDDEN) != 0 { throw Trouble("This folder is hidden. Novrin Recall does not read those.") }
        let mine = Self.real(place.path)
        if Paths.isBeneath(real, mine) { throw Trouble("This is the folder of Novrin Recall itself.") }
        return try turn.withLock {
            var all = folders
            for (n, f) in all.enumerated() {
                let a = f.path.lowercased(), b = real.lowercased()
                if a == b {
                    // Picked again, after it was replaced
                    guard f.identity != identity else { throw Trouble("“\(f.name)” is in the list already.") }
                    all[n].identity = identity
                    try save(all, foldersFile)
                    folders = all; dirty[f.id] = [""]; troubles[f.id] = nil; lastListing[f.id] = nil
                    turn.broadcast()
                    return all[n]
                }
                if Paths.isBeneath(b, a) { throw Trouble("This folder lies inside “\(f.name)”, which is in the list already.") }
                if Paths.isBeneath(a, b) { throw Trouble("“\(f.name)” lies inside this folder and is in the list. Take it out first, then add this one.") }
            }
            let f = Folder(id: UUID().uuidString, path: real, identity: identity)
            all.append(f)
            try save(all, foldersFile)
            folders = all; dirty[f.id] = [""]
            turn.broadcast()
            return f
        }
    }
    private static func real(_ p: String) -> String { realpath(p, nil).map { h in defer { free(h) }; return String(cString: h) } ?? p }
    public func pause(_ id: String, _ isPaused: Bool) throws {
        try turn.withLock {
            guard let n = folders.firstIndex(where: { $0.id == id }) else { return }
            var all = folders
            all[n].isPaused = isPaused
            try save(all, foldersFile)
            folders = all
            // What happened meanwhile is found out by listing it
            if !isPaused { dirty[id] = [""]; lastListing[id] = nil }
            turn.broadcast()
        }
        if isPaused { host.stop() }
        tell(always: true)
    }
    /// Takes a folder out. It is not searched any more from now on; its texts are deleted by the working thread, also after a restart.
    public func remove(_ id: String) throws {
        try turn.withLock {
            let all = folders.filter { $0.id != id }
            try save(all, foldersFile)
            folders = all; dirty[id] = nil; troubles[id] = nil; known.remove(id); wantsPurge = true
            doing = .deleting
            turn.broadcast()
        }
        host.stop()
        tell(always: true)
    }
    /// Deletes the index and the list of folders.
    public func deleteEverything() throws {
        try turn.withLock {
            try save([Folder](), foldersFile)
            try? FileManager.default.removeItem(at: place.appendingPathComponent("folders damaged.json"))
            folders = []; dirty = [:]; troubles = [:]; known = []; listed = []; wantsRemake = true; doing = .deleting; news = nil
            turn.broadcast()
        }
        host.stop()
    }
    /// Throws the index away and reads everything again.
    public func makeAnew() throws { turn.withLock { wantsRemake = true; known = []; for f in folders { dirty[f.id] = [""]; lastListing[f.id] = nil }; turn.broadcast() }; host.stop() }
    public func forgetNews() { turn.withLock { news = nil }; tell(always: true) }
    /// Looks at all folders now.
    public func lookAgain() { turn.withLock { wantsRetry = true; for f in folders where !f.isPaused { dirty[f.id] = [""]; lastListing[f.id] = nil }; turn.broadcast() } }

    // MARK: Questions

    private var active: [String] { turn.withLock { folders.map(\.id) } }
    public func search(_ question: String, _ filter: Filter = Filter()) throws -> Answer { try finder.search(question, filter, folders: active) }
    public func like(_ hit: Int64, _ filter: Filter = Filter()) throws -> Answer { try finder.like(hit, filter, folders: active) }
    public func unread(_ limit: Int = 2_000) throws -> [Unread] { let a = Set(active); return try store.unread(limit).filter { a.contains($0.folder) } }
    public func url(folder: String, path: String) -> URL? { turn.withLock { folders.first { $0.id == folder }.map { URL(fileURLWithPath: $0.path).appendingPathComponent(path) } } }
    /// Where the file is now, when it is still there and no link was put in its place.
    public func find(_ hit: Hit) throws -> URL {
        guard let u = url(folder: hit.folder, path: hit.path), let p = realpath(u.path, nil) else { throw Trouble("The file is not there any more, or its disk is away.") }
        defer { free(p) }
        guard String(cString: p).precomposedStringWithCanonicalMapping == u.path.precomposedStringWithCanonicalMapping, Kind(name: u.lastPathComponent) != nil else { throw Trouble("The file was moved. It is found again soon.") }
        return u
    }
    /// Bytes the index takes on the disk.
    public var size: Int { ["", "-wal"].reduce(0) { var s = stat(); return $0 + (lstat(place.appendingPathComponent("Index.noindex/recall.sqlite" + $1).path, &s) == 0 ? Int(s.st_size) : 0) } }
    /// A picture of the page with the words marked, or the text around the passage. Also this is done by the locked helper.
    public func preview(_ hit: Hit, question: String, width: Int) throws -> Preview {
        let terms = Words.terms(question)
        func pieces(_ t: [String]) -> Preview { .text(t.map { Piece(text: $0, marks: Finder.numbers(Words.marks(terms, in: $0), $0), isFound: $0 == hit.passage) }) }
        if hit.kind == .pdf || hit.kind == .picture, let (folder, x) = try store.entry(hit.id), let f = turn.withLock({ folders.first { $0.id == folder } }) {
            do { return .picture(try viewer.show(Walker.read(root: f.path, f.identity, x), name: x.name, page: hit.page, question: question, width: width)) } catch is CancellationError { throw CancellationError() } catch {
                // The text is still there when the file is away
                let t = try finder.around(hit.id, page: hit.page, passage: hit.passage)
                if t.isEmpty { throw error is Walker.Changed ? Trouble("The file was changed or moved. It is read again soon.") : (error as? Trouble) ?? Trouble("The file cannot be shown at the moment.") }
                return pieces(t)
            }
        }
        return pieces(try finder.around(hit.id, page: hit.page, passage: hit.passage))
    }

    // MARK: Work

    /// Nothing is left to do, for the tests.
    var isAtRest: Bool { turn.withLock { isOpen && doing == .resting && dirty.isEmpty && listing.isEmpty && listed.isEmpty && !wantsPurge && !wantsRemake } }

    private func work() {
        while !turn.withLock({ isStopped }) {
            var isBusy = false
            autoreleasepool {
                do { isBusy = try step(); if trouble != nil { turn.withLock { trouble = nil }; tell(always: true) } } catch let f as Database.Fault where f.isDamage {
                    do { try remake("The index was damaged. It is made anew from your files.") } catch { fail(error) }
                } catch { if !turn.withLock({ isStopped }) { fail(error) } }
            }
            turn.lock()
            let isDue = !settings.isPaused && folders.contains { !$0.isPaused && dirty[$0.id] != nil }
            if !isBusy, !isStopped, listed.isEmpty, !wantsPurge, !wantsRemake { turn.wait(until: Date(timeIntervalSinceNow: isDue ? min(1, gap) : 20)) }
            turn.unlock()
        }
    }
    private func fail(_ e: any Error) {
        turn.withLock { trouble = (e as? NoHelper)?.text ?? "The index cannot be used at the moment: \(e.localizedDescription)" }
        tell(always: true)
        turn.lock(); if !isStopped { turn.wait(until: Date(timeIntervalSinceNow: 15)) }; turn.unlock()
    }
    private func useModels() throws {
        try store.checkModels(meaning.signature)
        let store = store
        centres.open(try store.note("centres").map { Data($0.utf8) }) { try? store.note("centres", String(decoding: $0, as: UTF8.self)) }
    }
    private func noteOwn() { var s = stat(); own = lstat(Self.real(place.path), &s) == 0 ? s.st_ino : nil }
    private func remake(_ why: String?) throws {
        // When it fails it is tried again until it works: the user may have asked for everything to be deleted
        do { try store.remake(); try useModels() } catch { turn.withLock { wantsRemake = true; isOpen = false }; throw error }
        noteOwn()
        held = [:]
        turn.withLock { isOpen = true; if let why { news = why }; known = []; for f in folders { dirty[f.id] = [""]; lastListing[f.id] = nil } }
    }
    private func set(_ d: Status.Doing) {
        // Whatever comes after a file can take long, so the window hears of it at once
        let isNew = turn.withLock { let n = doing != d; doing = d; return n }
        if isNew { if case .reading = d { tell() } else { tell(always: true) } }
    }
    /// Tells the window how things stand, a few times a second at most.
    private func tell(always: Bool = false) {
        // One after the other, so that an older one never comes last
        telling.lock()
        defer { telling.unlock() }
        turn.lock()
        guard let report, always || doing == .resting || Date.now.timeIntervalSince(lastReport) > 0.4 else { turn.unlock(); return }
        lastReport = .now
        var s = Status()
        (s.doing, s.trouble, s.news) = (doing, trouble ?? left, news)
        let all = folders, t = troubles, k = known, l = listing
        turn.unlock()
        let counts = (try? store.counts()) ?? [:], langs = (try? store.languages()) ?? [:]
        s.folders = all.map { f in Status.Line(folder: f, count: counts[f.id] ?? FileCount(), trouble: t[f.id] ?? (l[f.id].map { Date.now.timeIntervalSince($0) > 30 } == true ? "The disk or server takes long to answer." : nil), isUnknown: !k.contains(f.id)) }
        s.open = (try? store.openVectors(meaning.usable)) ?? 0
        s.languages = langs.sorted { $0.value > $1.value }.map { l in Status.Language(id: l.key, passages: l.value, quality: { switch meaning.quality(l.key) { case .good: .good; case .fair: .fair; case .unmeasured: .unmeasured; case .none: .none } }()) }
        report(s)
    }

    private func step() throws -> Bool {
        if turn.withLock({ let w = wantsRemake; wantsRemake = false; return w }) { set(.deleting); try remake(nil); tell(always: true); return true }
        if !turn.withLock({ isOpen }) {
            let isNew = try store.open()
            try useModels()
            noteOwn()
            turn.withLock { isOpen = true; if isNew { news = "The index was damaged or from another version. It is made anew from your files." } }
            tell(always: true)
        }
        // Deleting comes before everything, also on battery
        if let left = turn.withLock({ () -> [String]? in defer { wantsPurge = false }; return wantsPurge ? folders.map(\.id) : nil }) {
            do {
                if let f = try store.strangers(left).first { set(.deleting); _ = try store.purge(f); turn.withLock { wantsPurge = true }; tell(); return true }
            } catch { turn.withLock { wantsPurge = true }; throw error }
            wipeAfter = .distantPast
            if !store.hasPurged { tell(always: true) }
            return true
        }
        if store.hasPurged, Date.now >= wipeAfter {
            set(.deleting)
            do { try store.tidy(whole: true); turn.withLock { left = nil } } catch let f as Database.Fault where f.isDamage { throw f } catch {
                // On a full disk for example. Everything else goes on meanwhile
                wipeAfter = .now + 600
                turn.withLock { left = "What was taken out cannot be found any more, but its text could not be wiped from the disk yet: \(error.localizedDescription). It is tried again every ten minutes. About \(size >> 20 + 1) MB of free space are needed." }
            }
            tell(always: true)
            return true
        }
        let (all, set) = turn.withLock { (folders, settings) }
        watch(all.filter { !$0.isPaused && !set.isPaused })
        if set.isPaused {
            // Going on lists everything again
            turn.withLock { listed = [] }
            return try halt("Paused")
        }

        // Listing costs little and finds out what was deleted, so it goes on on battery too
        if try takeLists() { return true }
        let now = Date.now
        // Folders that were away may be back
        turn.withLock { for f in all where !f.isPaused && troubles[f.id] != nil && now.timeIntervalSince(lastListing[f.id] ?? .distantPast) > 60 { dirty[f.id] = [""] } }
        let starts = turn.withLock { () -> [(Folder, Set<String>)] in
            var out: [(Folder, Set<String>)] = []
            for f in all where !f.isPaused && listing[f.id] == nil {
                guard let d = dirty[f.id], now.timeIntervalSince(lastListing[f.id] ?? .distantPast) > gap else { continue }
                dirty[f.id] = nil; listing[f.id] = now; lastListing[f.id] = now
                out.append((f, d.contains("") || d.count > 50 ? [""] : d.filter { x in !d.contains { $0 != x && Paths.isBeneath(x, $0) } }))
            }
            return out
        }
        for (f, places) in starts { list(f, places) }
        if turn.withLock({ let w = wantsRetry; wantsRetry = false; return w }) { try store.retry([Reason.recognition, Reason.forbidden]); turn.withLock { if recognition == .failed { recognition = .unknown } } }

        let p = power()
        if p.isHot { return try halt("Waiting until the Mac has cooled down") }
        if set.waitsOnBattery, p.isOnBattery { return try halt("Waiting for the power adapter") }
        if set.waitsOnBattery, p.isSaving { return try halt("Waiting while Low Power Mode is on") }

        if store.needsRebuild { self.set(.learning); try store.rebuildWords(); return true }
        let silent = turn.withLock { silent.union(troubles.keys) }
        if turn.withLock({ recognition != .preparing }) { unseen = [] }
        if now.timeIntervalSince(readsPruned) > 5 { readsPruned = now; reads = reads.compactMapValues { let new = $0.filter { now.timeIntervalSince($0) < 600 }; return new.isEmpty ? nil : new } }
        func readNext(pictures: Bool) throws -> Bool {
            let restless = Set(reads.filter { $0.value.count >= 4 }.keys)
            guard let n = try store.next(folders: all.filter { !$0.isPaused && !silent.contains($0.id) }.map(\.id), held: unseen.union(held.keys).union(restless), pictures: pictures) else { return false }
            restSince = nil
            reads[n.id, default: []].append(now)
            self.set(.reading(n.x.name))
            try read(n, all.first { $0.id == n.folder }!)
            tell()
            return true
        }
        // Pictures take longest, so they come after everything else is done
        if try readNext(pictures: false) { return true }
        let open = try store.withoutVector(meaning.usable, 32)
        if !open.isEmpty {
            restSince = nil
            self.set(.learning)
            // An empty one says that there is nothing to compare; it is not tried again
            try store.keep(open.map { ($0, meaning.passage($0.text, title: Words.title($0.name), lang: $0.lang) ?? []) })
            tell()
            return true
        }
        if try readNext(pictures: true) { return true }
        if turn.withLock({ recognition == .preparing }) { try tidy(); self.set(.preparing); return false }
        if turn.withLock({ !listing.isEmpty || !listed.isEmpty }) { self.set(.listing); return false }
        try tidy()
        self.set(.resting)
        if restSince == nil { restSince = .now; host.stop() }
        if let r = restSince, Date.now.timeIntervalSince(r) > 120 { meaning.rest(); asking.rest(); restSince = .distantFuture }
        return false
    }
    private func tidy() throws { if store.isUntidy { try store.tidy(whole: false) } }
    private func halt(_ why: String) throws -> Bool { try tidy(); set(.waiting(why)); host.stop(); return false }

    // MARK: Listing

    private func list(_ f: Folder, _ places: Set<String>) {
        // On a thread of its own: a server that does not answer holds up nothing but itself
        let own = own
        let t = Thread { [weak self] in
            let r: Result<Walker.Listing, Walker.Failure>
            do throws(Walker.Failure) {
                var all = Walker.Listing()
                for p in places.sorted() { let l = try Walker.list(root: f.path, f.identity, start: p, own: own, isCancelled: { self?.turn.withLock { self!.isStopped || !self!.folders.contains { $0.id == f.id } } ?? true }); all.files += l.files; all.closed += l.closed; all.isWhole = all.isWhole && l.isWhole }
                r = .success(all)
            } catch { r = .failure(error) }
            guard let self else { return }
            turn.withLock { listed.append((f.id, places, r)); listing[f.id] = nil; turn.broadcast() }
        }
        t.stackSize = 4 << 20
        t.qualityOfService = .utility
        t.start()
    }
    private func takeLists() throws -> Bool {
        guard let (id, places, r) = turn.withLock({ listed.isEmpty ? nil : listed.removeFirst() }) else { return false }
        // Taken out, paused or picked anew meanwhile
        guard turn.withLock({ folders.contains { $0.id == id && !$0.isPaused } }) else { return true }
        switch r {
        case .success(let l):
            do { try store.apply(l, folder: id, starts: places.sorted()) } catch { turn.withLock { dirty[id, default: []].formUnion(places) }; throw error }
            held = held.filter { $0.value != id }
            turn.withLock { troubles[id] = !l.isWhole ? "There are more than a million files in it. Please pick smaller folders. Texts of files that were deleted from it stay in the index until you take it out." : l.closed.contains("") ? "macOS does not let the app list this folder." : nil; known.insert(id) }
        case .failure(let e):
            // What is known stays: an unplugged disk is not a deleted folder
            turn.withLock {
                known.insert(id)
                troubles[id] = switch e {
                case .away: "The folder is not there at the moment. What was read from it can still be found."
                case .replaced: "Another folder is in its place now. Pick it again if it is the right one."
                case .forbidden: "macOS does not let the app read this folder. You can allow it in System Settings, Privacy & Security, Files & Folders."
                case .other(let c): "The folder cannot be listed: \(String(cString: strerror(c)))."
                }
            }
        }
        tell(always: true)
        return true
    }
    private func watch(_ all: [Folder]) {
        let paths = all.map(\.path).sorted()
        guard paths != watched else { return }
        watched = paths
        let w = paths.isEmpty ? nil : Watcher(paths) { [weak self] changed in self?.changed(changed) }
        turn.withLock { watcher = w }
    }
    private func changed(_ paths: [String]) {
        turn.withLock {
            for p in paths { for f in folders where Paths.isBeneath(p, f.path) || p.hasPrefix(f.path) || f.path.hasPrefix(p) { dirty[f.id, default: []].insert(Paths.isBeneath(p, f.path) ? Paths.rest(p, beneath: f.path) : "") } }
            turn.broadcast()
        }
    }

    // MARK: Reading

    private func read(_ n: Store.Next, _ f: Folder) throws {
        // It took the whole app down before
        if n.tries >= 3 { return try store.fail(n, Reason.reader) }
        let data: Data
        switch fetch(f, n.x) {
        case nil:
            turn.withLock { troubles[f.id] = "The disk or server does not answer." }
            return try store.postpone(n.id)
        case .failure(let e as Trouble): return try store.fail(n, e.text, leftOut: [Reason.secret, Reason.cloud].contains(e.text))
        case .failure(let e as Walker.Failure):
            if case .forbidden = e { return try store.fail(n, Reason.forbidden) }
            held[n.id] = f.id
            turn.withLock { dirty[f.id] = [""] }
            return try store.postpone(n.id)
        case .failure:
            // Changed since it was listed: the next listing knows more
            held[n.id] = f.id
            turn.withLock { _ = dirty[f.id, default: []].insert((n.x.path as NSString).deletingLastPathComponent) }
            return try store.postpone(n.id)
        case .success(let d): data = d
        }
        do {
            let r = try host.read(data, name: n.x.name)
            if r.pages.contains(where: { Rules.holdsKey($0.text) }) { return try store.fail(n, Reason.key, leftOut: true) }
            try store.keep(n, r.pages, note: r.note)
        } catch let t as Trouble { try store.fail(n, t.text) } catch is CancellationError { try store.postpone(n.id) } catch is NotReady {
            guard makeReady() else { return try store.fail(n, Reason.recognition) }
            unseen.insert(n.id)
            try store.postpone(n.id)
        } catch let e as NoHelper {
            try store.postpone(n.id)
            throw e
        } catch let e as ReaderHost.Fall {
            // Without this every file would be listed as unreadable
            if e == .crashed {
                guard let isSound = try? host.isSound() else { return try store.postpone(n.id) }
                if !isSound { try store.postpone(n.id); throw NoHelper() }
            }
            if e == .slow { try store.fail(n, Reason.slow) } else if n.tries >= 1 { try store.fail(n, Reason.reader) } else { try store.postpone(n.id, counts: true) }
        }
    }
    /// macOS gets its text recognition ready on the side; the other files go on meanwhile. False when that was tried and did not help.
    private func makeReady() -> Bool {
        let isNew = turn.withLock { () -> Bool? in
            switch recognition { case .unknown: recognition = .preparing; return true; case .preparing: return false; case .ready, .failed: return nil }
        }
        guard let isNew else { return false }
        if isNew {
            let t = Thread { [weak self, readier] in
                // macOS refuses now and then while it is busy, and works a little later
                var isDone = false
                for pause in [0, 5, 15, 30, 60, 120] {
                    for _ in 0..<pause * 5 { usleep(200_000); if self?.turn.withLock({ self!.isStopped }) ?? true { return } }
                    isDone = (try? readier.prepare()) != nil
                    if isDone { break }
                }
                guard let self else { return }
                // The helper that reads has to begin again to see it
                host.stop()
                turn.withLock { recognition = isDone ? .ready : .failed; turn.broadcast() }
            }
            t.qualityOfService = .utility
            t.start()
        }
        return true
    }
    /// The contents of a file, or nil when nothing comes in time.
    private func fetch(_ f: Folder, _ x: Found) -> Result<Data, any Error>? {
        final class Box: @unchecked Sendable { let turn = NSLock(); var r: Result<Data, any Error>?, isLate = false }
        let b = Box(), done = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            let r = Result { try Walker.read(root: f.path, f.identity, x) }
            let isLate = b.turn.withLock { b.r = r; return b.isLate }
            if isLate { self?.turn.withLock { _ = self?.silent.remove(f.id); self?.dirty[f.id] = [""] } }
            done.signal()
        }
        t.qualityOfService = .utility
        t.start()
        if done.wait(timeout: .now() + answerTime) == .success { return b.turn.withLock { b.r } }
        return b.turn.withLock { if let r = b.r { return r }; b.isLate = true; turn.withLock { _ = silent.insert(f.id) }; return nil }
    }
}

/// macOS tells which folders changed.
private final class Watcher {
    private var stream: FSEventStreamRef?
    private final class Body { let go: ([String]) -> Void; init(_ g: @escaping ([String]) -> Void) { go = g } }
    init?(_ paths: [String], _ go: @escaping @Sendable ([String]) -> Void) {
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Body(go)).toOpaque(), retain: nil, release: { Unmanaged<Body>.fromOpaque($0!).release() }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
            let p = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            Unmanaged<Body>.fromOpaque(info!).takeUnretainedValue().go((0..<count).map { n in let s = String(cString: p[n]); return s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s })
        }, &c, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "org.novrin.recall.watch", qos: .utility))
        guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); return nil }
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}
