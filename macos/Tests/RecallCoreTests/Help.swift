import Foundation
import Testing
@testable import RecallCore

/// A folder of its own for one test, gone afterwards. Its path has no links in it.
final class Sandbox {
    let url: URL
    init() {
        url = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("recall-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url.appendingPathComponent("docs"), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    /// `/private/var` is the real place of `/var`.
    static func real(_ u: URL) -> String { let p = realpath(u.path, nil)!; defer { free(p) }; return String(cString: p) }
    var docs: URL { URL(fileURLWithPath: Self.real(url.appendingPathComponent("docs")), isDirectory: true) }
    var place: URL { url.appendingPathComponent("app", isDirectory: true) }
    @discardableResult func write(_ name: String, _ data: Data) -> URL {
        let u = docs.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: u)
        return u
    }
    @discardableResult func write(_ name: String, _ text: String) -> URL { write(name, Data(text.utf8)) }
}
/// The app itself, built with the tests; it is its own helper.
/// `RECALL_PROGRAM=<file>` tries the helper of a packaged app instead: it is signed in another way.
let program: URL = ProcessInfo.processInfo.environment["RECALL_PROGRAM"].map { URL(fileURLWithPath: $0) } ?? Bundle(for: Sandbox.self).bundleURL.deletingLastPathComponent().appendingPathComponent("NovrinRecall")

func extract(_ data: Data, _ name: String) throws -> (text: String, pages: [Page], note: String?) {
    var pages: [Page] = []
    let note = try Extract.read(data, name: name) { pages.append($0) }
    return (pages.map(\.text).joined(separator: "\n"), pages, note)
}
func fault(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch let t as Trouble { return t.text } catch { return "\(error)" } }
