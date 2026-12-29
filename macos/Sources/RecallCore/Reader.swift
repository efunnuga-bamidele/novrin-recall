import Darwin
import Foundation

/// What the app and its helper say to each other: a letter, a length, and that many bytes.
enum Wire {
    enum Job: String, Codable { case ready, read, show }
    struct Order: Codable { var job: Job, name = "", page = 0, question = "", width = 0 }
    static let page = UInt8(ascii: "P"), end = UInt8(ascii: "E"), trouble = UInt8(ascii: "T"), notReady = UInt8(ascii: "N"), picture = UInt8(ascii: "I"), order = UInt8(ascii: "O"), data = UInt8(ascii: "D")
    static func head(_ kind: UInt8, _ count: Int) -> Data { var d = Data([kind]); for k in 0..<8 { d.append(UInt8(truncatingIfNeeded: count >> (8 * k))) }; return d }
    static func count(_ d: Data) -> Int { d.dropFirst().reversed().reduce(0) { $0 << 8 | Int($1) } }
}

/// The helper: the app started with `--reader`, locked in by macOS. It gets the contents of files through a pipe and gives back text.
public enum Reader {
    public static let word = "--reader"

    public static func serve() -> Never {
        let parent = getppid()
        // Ends with the app, also in the middle of a file
        let watch = Thread { while true { sleep(2); if getppid() != parent { _exit(0) } } }
        watch.stackSize = 1 << 19
        watch.start()
        // What frameworks print must not get into the answers
        let out = dup(STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDERR_FILENO)
        func say(_ kind: UInt8, _ d: Data) {
            let all = Wire.head(kind, d.count) + d
            all.withUnsafeBytes { p in var at = 0; while at < p.count { let n = write(out, p.baseAddress! + at, p.count - at); if n <= 0 { if errno == EINTR { continue }; _exit(0) }; at += n } }
        }
        func take(_ want: UInt8) -> Data {
            func get(_ n: Int) -> Data { var d = Data(count: n), at = 0; while at < n { let k = d.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress! + at, n - at) }; if k < 0, errno == EINTR { continue }; if k <= 0 { _exit(0) }; at += k }; return d }
            let h = get(9)
            guard h[0] == want else { _exit(2) }
            return get(Wire.count(h))
        }
        while true {
            guard let o = try? JSONDecoder().decode(Wire.Order.self, from: take(Wire.order)) else { _exit(2) }
            let data = take(Wire.data)
            autoreleasepool {
                do {
                    switch o.job {
                    case .ready:
                        guard try !Pictures.text(Pictures.sample()).isEmpty else { throw NotReady() }
                        say(Wire.end, Data())
                    case .read:
                        let note = try Extract.read(data, name: o.name) { p in say(Wire.page, (try? JSONEncoder().encode(p)) ?? Data()) }
                        say(Wire.end, Data((note ?? "").utf8))
                    case .show: say(Wire.picture, try Pictures.show(data, name: o.name, page: o.page, terms: Words.terms(o.question), width: min(3_000, max(100, o.width))).wire)
                    }
                } catch is NotReady { say(Wire.notReady, Data()) } catch { say(Wire.trouble, Data(((error as? Trouble)?.text ?? Reason.damaged).utf8)) }
            }
        }
    }
}

/// The packaged app has the helper as a second program in `Contents/Helpers`. Started from `Contents/MacOS` it would count as an app, and the text recognition of macOS does not work for one that is locked in.
public func readerProgram(of app: Bundle = .main) -> URL {
    let own = app.bundleURL.appendingPathComponent("Contents/Helpers/NovrinRecallReader")
    return FileManager.default.isExecutableFile(atPath: own.path) ? own : app.executableURL!
}

/// Starts the helper, hands it one file at a time, and ends it when it hangs.
public final class ReaderHost: @unchecked Sendable {
    public struct Patience: Sendable {
        /// Seconds without a word, seconds in all, bytes of memory.
        public var quiet = 60.0, whole = 600.0, memory: UInt64 = 2 << 30
        public init() {}
    }
    /// The helper ended by itself or had to be ended.
    enum Fall: Error { case crashed, slow, memory }

    private let program: URL, quality: QualityOfService, patience: Patience
    private let turn = NSLock()
    private var process: Process?, input: Int32 = -1, output: Int32 = -1, jobs = 0
    private let stopping = Flag()
    /// Files the helper was started for, for the tests.
    private(set) var starts = 0

    public init(program: URL, quality: QualityOfService = .background, patience: Patience = Patience()) { (self.program, self.quality, self.patience) = (program, quality, patience) }
    deinit { end() }

    static let sandbox = "/usr/bin/sandbox-exec"
    /// The folder of the program itself can be listed: without that macOS does not prepare its text recognition.
    /// Everything is allowed that macOS needs for its own frameworks; what could carry a text away or fetch one is not.
    static func rules(program: String, caches: [String], mayPrepare: Bool) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let own = caches.map { "(subpath \(q($0)))" }.joined()
        return """
        (version 1)(allow default)
        (deny network*)
        (deny file-write*)(allow file-write* (literal "/dev/null"))
        (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp") (subpath "/Network") (subpath "/Library/Application Support") (subpath "/Library/Preferences") (subpath "/Applications") (subpath "/opt") (subpath "/usr/local") (subpath "/private/etc"))
        (allow file-read-data (literal \(q(program))) (literal \(q((program as NSString).deletingLastPathComponent))) \(own))
        \(mayPrepare ? "(allow file-write* \(own))" : "")
        (deny process-fork)(deny process-exec)(allow process-exec (literal \(q(program))))
        (deny user-preference-write)(deny user-preference-read)(deny distributed-notification-post)(deny authorization-right-obtain)(deny job-creation)
        (deny appleevent-send)(deny signal (target others))
        (deny mach-lookup (global-name-regex #"^com\\.apple\\.pasteboard") (global-name-regex #"^com\\.apple\\.coreservices\\.(launchservicesd|appleevents|quarantine)") (global-name "com.apple.lsd.open") (global-name "com.apple.nsurlsessiond") (global-name "com.apple.dnssd.service") (global-name-regex #"^com\\.apple\\.(SecurityServer|securityd|secd|security\\.|tccd|accountsd|cloudd|bird|CoreLocation|identityservicesd)") (global-name-regex #"^com\\.apple\\.(metadata|spotlight)"))
        """
    }
    private static func caches(_ program: URL) -> [String] {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        // macOS names the folder after the program, since the helper does not lie where an app has its main program
        return ["\(home)/Library/Caches/\(program.lastPathComponent)"]
    }

    private func start(mayPrepare: Bool) throws {
        end()
        // As the lock compares it. Foundation would leave out the /private of an app that macOS starts from a temporary folder
        guard let r = realpath(program.path, nil) else { throw NoHelper(text: "The app was moved or deleted. Quit it and open it again.") }
        let real = URL(fileURLWithPath: String(cString: r))
        free(r)
        guard FileManager.default.isExecutableFile(atPath: Self.sandbox) else { throw NoHelper(text: "This macOS has no way to lock the reader in, so nothing is read.") }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: Self.sandbox)
        p.arguments = ["-p", Self.rules(program: real.path, caches: Self.caches(real), mayPrepare: mayPrepare), real.path, Reader.word]
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = quality
        do { try p.run() } catch { throw NoHelper() }
        (input, output) = (dup(i.fileHandleForWriting.fileDescriptor), dup(o.fileHandleForReading.fileDescriptor))
        for f in [input, output] { _ = fcntl(f, F_SETFL, fcntl(f, F_GETFL) | O_NONBLOCK); _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        try? i.fileHandleForWriting.close()
        try? o.fileHandleForReading.close()
        (process, jobs) = (p, 0)
        starts += 1
    }
    private func end() {
        if input >= 0 { close(input) }
        if output >= 0 { close(output) }
        (input, output) = (-1, -1)
        if let p = process { if p.isRunning { kill(p.processIdentifier, SIGKILL) }; p.waitUntilExit() }
        process = nil
    }
    /// Ends the helper, also in the middle of a file. The next file starts a new one.
    public func stop() { stopping.set(true); turn.withLock { end() }; stopping.set(false) }

    private func memory() -> UInt64 {
        guard let p = process else { return 0 }
        var r = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p.processIdentifier, RUSAGE_INFO_V2, $0) } }
        return ok == 0 ? r.ri_phys_footprint : 0
    }

    /// One order. `take` gets every answer; it returns true with the last one.
    private func run(_ o: Wire.Order, _ data: Data, mayPrepare: Bool = false, whole: Double? = nil, quiet: Double? = nil, _ take: (UInt8, Data) throws -> Bool) throws {
        try turn.withLock {
            // A fresh helper now and then gives back what frameworks do not
            if process?.isRunning != true || mayPrepare || jobs >= 300 || memory() > 600 << 20 { try start(mayPrepare: mayPrepare) }
            jobs += 1
            var isDone = false
            // Whatever goes wrong, the next file gets a new helper
            defer { if !isDone || mayPrepare { end() } }
            let begin = ProcessInfo.processInfo.systemUptime
            var last = begin
            func wait(_ f: Int32, _ e: Int32) throws {
                while true {
                    if stopping.isSet { throw CancellationError() }
                    var p = pollfd(fd: f, events: Int16(e), revents: 0)
                    let n = poll(&p, 1, 200), now = ProcessInfo.processInfo.systemUptime
                    if n > 0 { return }
                    if now - last > quiet ?? patience.quiet || now - begin > whole ?? patience.whole { throw Fall.slow }
                    if memory() > patience.memory { throw Fall.memory }
                }
            }
            func send(_ d: Data) throws {
                try d.withUnsafeBytes { p in
                    var at = 0
                    while at < p.count {
                        let n = write(input, p.baseAddress! + at, p.count - at)
                        if n > 0 { at += n; last = ProcessInfo.processInfo.systemUptime } else if errno == EAGAIN { try wait(input, POLLOUT) } else if errno != EINTR { throw Fall.crashed }
                    }
                }
            }
            func get(_ count: Int) throws -> Data {
                var d = Data(count: count), at = 0
                while at < count {
                    let n = d.withUnsafeMutableBytes { Darwin.read(output, $0.baseAddress! + at, count - at) }
                    if n > 0 { at += n; last = ProcessInfo.processInfo.systemUptime } else if n < 0, errno == EAGAIN { try wait(output, POLLIN) } else if n == 0 || errno != EINTR { throw Fall.crashed }
                    if ProcessInfo.processInfo.systemUptime - begin > whole ?? patience.whole { throw Fall.slow }
                }
                return d
            }
            let order = try JSONEncoder().encode(o)
            try send(Wire.head(Wire.order, order.count) + order)
            try send(Wire.head(Wire.data, data.count))
            try send(data)
            while true {
                let h = try get(9), n = Wire.count(h)
                guard n >= 0, n <= 64 << 20 else { throw Fall.crashed }
                let d = try get(n)
                if memory() > patience.memory { throw Fall.memory }
                switch h[0] {
                case Wire.trouble: isDone = true; throw Trouble(String(String(decoding: d, as: UTF8.self).prefix(300)))
                case Wire.notReady: throw NotReady()
                default: if try take(h[0], d) { isDone = true; return }
                }
            }
        }
    }

    /// Whether it reads at all: tried with an invented text, before a file gets the blame.
    func isSound() throws -> Bool {
        do { return try read(Data("ready".utf8), name: "a.txt").pages.first?.text == "ready" } catch let e as CancellationError { throw e } catch { return false }
    }
    /// The pages of a file, and what was left out.
    func read(_ data: Data, name: String) throws -> (pages: [Page], note: String?) {
        var pages: [Page] = [], note: String?, room = Limits.letters * 4 + 1_000_000
        do { try run(Wire.Order(job: .read, name: name), data) { kind, d in
            switch kind {
            case Wire.page:
                room -= d.count / 2
                guard room > 0, pages.count <= Limits.pages + 10, let p = try? JSONDecoder().decode(Page.self, from: d) else { throw Fall.crashed }
                pages.append(p)
                return false
            case Wire.end: note = d.isEmpty ? nil : String(String(decoding: d, as: UTF8.self).prefix(300)); return true
            default: throw Fall.crashed
            }
        } } catch Fall.slow where !pages.isEmpty {
            // A long scan: what was read so far is worth keeping
            note = "Reading it took too long. Only the first part is in the index."
        }
        return (pages, note)
    }
    /// A picture of a page with the words of the question marked.
    func show(_ data: Data, name: String, page: Int, question: String, width: Int) throws -> Drawing {
        var out: Drawing?
        try run(Wire.Order(job: .show, name: name, page: page, question: question, width: width), data, whole: 30, quiet: 30) { kind, d in guard kind == Wire.picture, let p = Drawing(wire: d) else { throw Fall.crashed }; out = p; return true }
        return out!
    }
    /// Lets macOS get its text recognition ready. Takes a minute or two the first time; the helper sees no file of the user.
    func prepare() throws {
        try run(Wire.Order(job: .ready), Data(), mayPrepare: true, whole: 900, quiet: 900) { kind, _ in guard kind == Wire.end else { throw Fall.crashed }; return true }
    }
}

/// The helper does not work; no file is to blame.
struct NoHelper: Error { var text = "The part of the app that reads files does not start. Quit the app and open it again. What was read before can still be found." }

/// Yes or no, for any thread.
final class Flag: @unchecked Sendable {
    private let turn = NSLock()
    private var on = false
    var isSet: Bool { turn.withLock { on } }
    func set(_ x: Bool) { turn.withLock { on = x } }
}
