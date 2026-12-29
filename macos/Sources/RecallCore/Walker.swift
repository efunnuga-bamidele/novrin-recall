import Darwin
import Foundation

public struct Trouble: Error, Equatable, LocalizedError, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

/// Which folder it is, not only what it is called: another disk can have the same name.
public struct Identity: Codable, Equatable, Sendable { public var volume: String, number: UInt64 }

/// One file as it stands in a folder.
struct Found: Equatable, Sendable {
    /// Beneath the picked folder.
    var path: String
    var size: Int64, changed: Int64, device: Int64, number: Int64
    /// Why it is not read.
    var refusal: String?
    var name: String { (path as NSString).lastPathComponent }
}

/// Lists a folder and opens its files, without ever following a link or leaving the disk.
enum Walker {
    struct Listing: Sendable {
        var files: [Found] = []
        /// Folders that could not be listed. What is known beneath them stays known.
        var closed: [String] = []
        /// Too many files, or cut off.
        var isWhole = true
    }
    enum Failure: Error { case away, replaced, forbidden, other(Int32) }

    /// Reading must not fetch files from iCloud, nor note when a file was read.
    static let calm: Void = {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        _ = setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, IOPOL_ATIME_UPDATES_OFF)
    }()

    static func identity(_ path: String) -> Identity? {
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return nil }
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return Identity(volume: v ?? "", number: s.st_ino)
    }

    /// The folder, opened, and only when it is still the one that was picked.
    private static func open(root: String, _ identity: Identity) throws(Failure) -> Int32 {
        _ = calm
        let f = Darwin.open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { throw errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .away : errno == EPERM || errno == EACCES ? .forbidden : .other(errno) }
        var s = stat()
        guard fstat(f, &s) == 0, s.st_ino == identity.number, Self.identity(root) == identity else { close(f); throw .replaced }
        return f
    }

    /// Everything of a kind that is read, beneath `start` ("" is all). `own` is the app's own folder.
    static func list(root: String, _ identity: Identity, start: String = "", own: UInt64? = nil, isCancelled: () -> Bool = { false }) throws(Failure) -> Listing {
        let top = try open(root: root, identity)
        var base = stat()
        fstat(top, &base)
        var out = Listing(), count = 0
        // Down to where it starts, with the same rules on the way
        var f = top, at = ""
        for part in start.split(separator: "/").map(String.init) {
            // A change deep inside a mail folder does not make it readable
            if refused(folder: part) || isPackage(root + "/" + (at.isEmpty ? part : at + "/" + part)) { close(f); return out }
            guard let names = names(of: f) else { close(f); out.closed.append(at); return out }
            if Rules.isProgramFolder(((at.isEmpty ? root : at) as NSString).lastPathComponent, holding: names) { close(f); return out }
            let next = openat(f, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), code = errno
            close(f)
            at += (at.isEmpty ? "" : "/") + part
            guard next >= 0 else { if code != ENOENT && code != ENOTDIR && code != ELOOP { out.closed.append(at) }; return out }
            var s = stat()
            guard fstat(next, &s) == 0, s.st_dev == base.st_dev, s.st_ino != own, s.st_flags & UInt32(UF_HIDDEN) == 0 else { close(next); return out }
            if s.st_flags & UInt32(SF_DATALESS) != 0 { close(next); out.closed.append(at); return out }
            f = next
        }
        func walk(_ f: Int32, _ path: String, _ depth: Int) {
            guard let d = fdopendir(f) else { close(f); out.closed.append(path); return }
            defer { closedir(d) }
            var names: [String] = []
            while true {
                errno = 0
                guard let e = readdir(d) else { if errno != 0 { out.closed.append(path) }; break }
                let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(validatingCString: $0) } }
                if let n, !n.hasPrefix(".") { names.append(n) }
                count += 1
                if count > Limits.entries || isCancelled() { out.isWhole = false; return }
            }
            if Rules.isProgramFolder(((path.isEmpty ? root : path) as NSString).lastPathComponent, holding: names) { return }
            for n in names.sorted() {
                if !out.isWhole { return }
                var s = stat()
                guard fstatat(dirfd(d), n, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
                let below = path.isEmpty ? n : path + "/" + n
                switch s.st_mode & S_IFMT {
                case S_IFDIR:
                    if refused(folder: n) || s.st_dev != base.st_dev || s.st_ino == own || isPackage(root + "/" + below) { continue }
                    // Listing a folder that is only in iCloud would fetch it
                    if s.st_flags & UInt32(SF_DATALESS) != 0 || depth >= Limits.depth { out.closed.append(below); continue }
                    let next = openat(dirfd(d), n, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if next < 0 { out.closed.append(below) } else { walk(next, below, depth + 1) }
                case S_IFREG:
                    guard let kind = Kind(name: n), !n.hasPrefix("~$") else { continue }
                    var x = Found(path: below, size: s.st_size, changed: Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec), device: Int64(s.st_dev), number: Int64(bitPattern: s.st_ino))
                    if Rules.looksSecret(n) { x.refusal = Reason.secret }
                    else if s.st_flags & UInt32(SF_DATALESS) != 0 { x.refusal = Reason.cloud }
                    else if s.st_size > kind.most { x.refusal = "The file is larger than \(kind.most >> 20) MB." }
                    out.files.append(x)
                default: continue
                }
            }
        }
        walk(f, at, 0)
        return out
    }
    /// What stands in an open folder, or nil when it cannot be listed.
    private static func names(of f: Int32) -> [String]? {
        guard let d = fdopendir(openat(f, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)) else { return nil }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            if let n = withUnsafePointer(to: &e.pointee.d_name, { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(validatingCString: $0) } }) { out.append(n) }
            if out.count > Limits.entries { return nil }
        }
        return out
    }
    /// Folders that the Finder shows as one file; which ones depends on the apps of this Mac.
    private static func isPackage(_ path: String) -> Bool { (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) == true }
    private static func refused(folder n: String) -> Bool { n.hasPrefix(".") || Rules.looksSecret(n) || Rules.isPackage(n) || Rules.isMachineFolder(n) }

    /// The contents of a file, when it is still the file that was listed. Goes down folder by folder, so no link on the way can lead outside.
    static func read(root: String, _ identity: Identity, _ x: Found) throws -> Data {
        var f = try open(root: root, identity)
        defer { close(f) }
        var base = stat()
        fstat(f, &base)
        let parts = x.path.split(separator: "/").map(String.init)
        guard let last = parts.last, !parts.contains(".."), !parts.dropLast().contains(where: refused(folder:)), !last.hasPrefix("."), !Rules.looksSecret(last), let kind = Kind(name: last) else { throw Trouble(Reason.secret) }
        for (n, part) in parts.enumerated() {
            let isLast = n == parts.count - 1
            let next = openat(f, part, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (isLast ? O_NONBLOCK : O_DIRECTORY))
            guard next >= 0 else { throw errno == ENOENT || errno == ELOOP || errno == ENOTDIR ? Changed() : Trouble(errno == EPERM || errno == EACCES ? Reason.forbidden : errno == EDEADLK ? Reason.cloud : String(cString: strerror(errno))) }
            close(f)
            f = next
            var s = stat()
            guard fstat(f, &s) == 0, s.st_flags & UInt32(UF_HIDDEN) == 0 else { throw Changed() }
        }
        var s = stat()
        guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_dev == base.st_dev, matches(s, x) else { throw Changed() }
        guard s.st_flags & UInt32(SF_DATALESS) == 0 else { throw Trouble(Reason.cloud) }
        guard s.st_size <= kind.most else { throw Trouble("The file is larger than \(kind.most >> 20) MB.") }
        var out = Data(count: Int(s.st_size)), at = 0
        while at < out.count {
            let n = out.withUnsafeMutableBytes { Darwin.read(f, $0.baseAddress! + at, min($0.count - at, 4 << 20)) }
            if n < 0 { if errno == EINTR { continue }; throw Trouble(errno == EDEADLK ? Reason.cloud : String(cString: strerror(errno))) }
            if n == 0 { throw Changed() }
            at += n
        }
        guard fstat(f, &s) == 0, matches(s, x) else { throw Changed() }
        return out
    }
    /// The file is not the one that was listed any more; the next listing brings the new one.
    struct Changed: Error {}
    private static func matches(_ s: stat, _ x: Found) -> Bool {
        s.st_size == x.size && Int64(bitPattern: s.st_ino) == x.number && Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec) == x.changed
    }
}

public enum Reason {
    static let secret = "The name looks as if it holds passwords or keys."
    static let key = "It holds a private key."
    static let cloud = "It is only in iCloud. Download it in the Finder, then it is read."
    static let forbidden = "macOS does not let the app open it."
    static let locked = "It is protected with a password."
    static let damaged = "It is damaged or not complete."
    static let reader = "It stopped the reader twice. It is tried again when it changes."
    static let slow = "Reading it took too long."
    static let recognition = "macOS did not get its text recognition ready."
}
