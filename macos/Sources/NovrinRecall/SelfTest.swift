#if DEBUG
import AppKit
import RecallCore
import SwiftUI

/// `NOVRIN_SELFTEST=<empty folder>` drives the real window through its own field, buttons, menus and keys with invented documents, and quits. Exit code 0 when everything was right.
/// The windows are transparent, and nothing outside the folder is read or touched.
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static var bad = 0, checks = 0, started = Date.now, mayEnd = false

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard let folder else { return false }
        if ProcessInfo.processInfo.environment["NOVRIN_CRASH"] != nil { crash(app, folder); return true }
        started = .now
        // Not on the main thread: it also ends an app that hangs. Getting the text recognition ready takes a minute with a new build
        DispatchQueue.global().asyncAfter(deadline: .now() + 170) { print("BAD  done within 170 s"); fflush(stdout); _exit(1) }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in
                let w = n.object as? NSWindow
                MainActor.assumeIsolated { if let w, w.alphaValue > 0 { w.alphaValue = 0; w.ignoresMouseEvents = true } }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { say("the app quits when asked", mayEnd); sum() } }
        Task { await run(app, folder); say("the app ends by itself", false); sum() }
        return true
    }
    private static func sum() -> Never {
        print(bad == 0 ? "ok   all \(checks) checks" : "BAD  \(bad) of \(checks) wrong", String(format: "in %.1f s", Date.now.timeIntervalSince(started)))
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static func say(_ what: String, _ ok: Bool) { checks += 1; if !ok { bad += 1 }; print(ok ? "ok  " : "BAD ", what, String(format: "(%.1f)", Date.now.timeIntervalSince(started))); fflush(stdout) }
    @discardableResult private static func wait(_ check: () -> Bool) async -> Bool { await wait(6, check) }
    @discardableResult private static func wait(_ s: Double, _ check: () -> Bool) async -> Bool {
        let end = Date.now + s
        while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return check()
    }
    private static func expect(_ what: String, _ check: () -> Bool) async { await expect(what, 8, check) }
    private static func expect(_ what: String, _ s: Double, _ check: () -> Bool) async { say(what, await wait(s, check)) }

    // MARK: The window, as VoiceOver reads it

    private static func children(_ e: AnyObject) -> [AnyObject] { (e.accessibilityChildren?() ?? []).map { $0 as AnyObject } }
    private static func strings(_ e: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { n in
            let s = NSSelectorFromString(n)
            return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? String : nil
        }
    }
    private static func all(_ e: AnyObject) -> [AnyObject] { [e] + children(e).flatMap(all) }
    private static func shows(_ s: String, _ w: NSWindow) -> Bool { w.contentView.map { all($0).flatMap(strings).contains { $0.contains(s) } } ?? false }
    private static func control(_ name: String, _ w: NSWindow, prefix: Bool = false) -> AnyObject? {
        w.contentView.flatMap { all($0).first { let r = $0.accessibilityRole?() ?? nil; return (r == .button || r == .checkBox || r == .radioButton) && strings($0).contains { prefix ? $0.hasPrefix(name) : $0 == name } } }
    }
    private static func press(_ name: String, _ w: NSWindow, prefix: Bool = false) async {
        guard await wait(5, { control(name, w, prefix: prefix) != nil }) else { return say("there is “\(name)” to press", false) }
        // From the run loop, as a click comes
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = control(name, w, prefix: prefix)?.accessibilityPerformPress?() } }
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func views<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { v.map { [($0 as? T)].compactMap(\.self) + $0.subviews.flatMap { views($0, type) } } ?? [] }
    private static func top(_ w: NSWindow) -> NSWindow { w.attachedSheet ?? w }

    // MARK: Field and keys

    private static func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        // Built as the keyboard's own; it is not sent to the system
        let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        c.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        return NSEvent(cgEvent: c)!
    }
    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
        if NSApp.mainMenu?.performKeyEquivalent(with: event(code, flags)) != true { say("the menu has the key \(code)", false) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    private static func type(_ text: String, _ w: NSWindow) async {
        func find() -> NSTextField? { views(w.contentView, NSTextField.self).first(where: \.isEditable) }
        guard await wait(5, { find() != nil }), let f = find() else { return say("there is a search field", false) }
        w.makeFirstResponder(f)
        let e = f.currentEditor() as? NSTextView
        e?.selectAll(nil)
        if text.isEmpty { e?.delete(nil) }
        for c in text { e?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)); try? await Task.sleep(for: .milliseconds(4)) }
        try? await Task.sleep(for: .milliseconds(200))
    }
    private static func choose(_ title: String, _ w: NSWindow) async {
        func find() -> (NSPopUpButton, Int)? { for p in views(w.contentView, NSPopUpButton.self) { p.menu?.update(); if let n = p.menu?.items.firstIndex(where: { $0.title == title }) { return (p, n) } }; return nil }
        guard await wait(4, { find() != nil }), let (p, n) = find() else { return say("a menu has “\(title)”", false) }
        p.menu?.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }

    // MARK: Other apps, and the disk

    /// A second app that is killed while it reads.
    private static func crash(_ app: AppDelegate, _ folder: URL) {
        let many = folder.appendingPathComponent("Many")
        for n in 0..<80 { Demo.write(many.appendingPathComponent("n\(n).txt"), Data("Letter \(n) about the otterbridge and its keeper.".utf8)) }
        app.model.set { $0.waitsOnBattery = false }
        app.model.add([many])
        Task { while app.model.status.count.read < 15 { try? await Task.sleep(for: .milliseconds(5)) }; kill(getpid(), SIGKILL) }
    }
    private static func second(_ folder: URL, _ more: [String: String] = [:]) -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.environment = ProcessInfo.processInfo.environment.merging(["NOVRIN_SELFTEST": folder.path].merging(more) { $1 }) { $1 }
        p.standardOutput = FileHandle.nullDevice
        try! p.run()
        return p
    }
    /// Files of the app that hold these bytes.
    private static func holds(_ place: URL, _ s: String) -> Bool {
        ((FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)?.allObjects ?? []) as! [URL]).contains { (try? Data(contentsOf: $0))?.range(of: Data(s.utf8)) != nil }
    }
    private static func stamps(_ u: URL) -> [String] {
        ((FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects ?? []) as! [URL]).map { x in var s = stat(); lstat(x.path, &s); return "\(x.lastPathComponent) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec) \(s.st_mode)" }.sorted()
    }

    private static func run(_ app: AppDelegate, _ root: URL) async {
        let m = app.model, w = app.window, place = m.engine.place
        var opened: [(String, Bool)] = []
        m.hand = { opened.append(($0.lastPathComponent, $1)) }
        say("nothing real is touched", place.path.hasPrefix(root.path) && Demo.papers.path.hasPrefix(root.path))
        w.setFrameAutosaveName("")
        // SwiftUI fills its tree for VoiceOver only when asked; this is for this app alone
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        w.alphaValue = 0
        w.makeKeyAndOrderFront(nil)
        let before = stamps(Demo.papers) + stamps(Demo.work)

        // First start
        await expect("the first page asks for a folder", { control("Pick a Folder", w) != nil && shows("Reads only the folders you pick", w) })
        try? await Task.sleep(for: .milliseconds(500))
        say("and nothing is read before", m.status.count.all == 0 && !holds(place, "roof"))
        m.set { $0.waitsOnBattery = false }
        m.add([URL(fileURLWithPath: "/Library")])
        await expect("a folder of the system is refused", { shows("belongs to macOS", w) })
        await press("Dismiss", w)
        m.add([Demo.papers, Demo.work])

        // Words
        await expect("the search page is there", { shows("can be found", w) || shows("Nothing has been read yet", w) })
        await type("scaffold", w)
        await expect("a word in a PDF, with its page", 30) { m.answer?.hits.first?.name == "Roof repair quote.pdf" && m.answer?.hits.first?.page == 2 && control("Roof repair quote.pdf, Page 2, Same words", w, prefix: true) != nil }
        await expect("the page is shown as a picture", 15) { if case .picture(let d) = m.preview { return NSImage(data: d) != nil }; return false }
        await press("Open", w)
        await expect("Open opens it", { opened.last.map { $0 == ("Roof repair quote.pdf", false) } == true })
        await key(15)
        await expect("⌘R shows it in the Finder", { opened.last.map { $0 == ("Roof repair quote.pdf", true) } == true })
        for (q, name) in [("rubber mats", "Minutes 3 November.md"), ("lathe", "Budget 2027.xlsx"), ("coffee", "Kick-off.pptx"), ("radiators", "Letter to the landlord.docx"), ("tomatoes", "Tomatoes.rtf"), ("Mitgliedschaft", "Kündigung Fitnessstudio.txt")] {
            await type(q, w)
            await expect("“\(q)” finds \(name)", 20) { m.answer?.hits.first?.name.precomposedStringWithCanonicalMapping == name }
        }
        await type("heronsecret", w)
        await expect("what is in a file of passwords is not found", { m.answer?.hits.contains { $0.hasWords } == false && !holds(place, "heronsecret") })

        // Meaning
        await expect("the meanings are worked out", 60) { m.status.open == 0 && m.status.count.read >= 11 }
        await type("the flat is freezing", w)
        await expect("a question finds a file without its words", 12) { m.answer?.hits.contains { $0.name == "Letter to the landlord.docx" && $0.hasMeaning } == true && shows("Similar meaning", w) }
        await type("vacation at the seaside", w)
        await expect("and says that these are only near", 12) { m.answer?.hits.first?.name == "Coast in June.txt" && shows("may not fit", w) }
        await press("More Like This", w)
        await expect("more like this", { shows("Like “Coast in June.txt”", w) || shows("No file is much like it", w) })
        await press("Back", w)
        await expect("and back", { m.like == nil && m.answer?.hits.first?.name == "Coast in June.txt" })

        // Filters
        await type("machines", w)
        await expect("several files", { (m.answer?.hits.count ?? 0) > 1 })
        await press("Slides", w)
        await expect("the kind narrows it", { m.answer?.hits.map(\.name) == ["Kick-off.pptx"] })
        await press("Slides", w)
        await choose("Papers", w)
        await expect("the folder does too", { m.folder != nil && m.answer?.hits.contains { $0.name == "Kick-off.pptx" } == false })
        await choose("Older than 12 months", w)
        await expect("and the day; nothing is left", { m.answer?.hits.isEmpty == true && shows("Nothing found", w) })
        await press("Clear Filters", w)
        await expect("clearing brings them back", { m.filter.isEmpty && (m.answer?.hits.count ?? 0) > 1 })
        let first = m.picked
        w.sendEvent(event(125, [.numericPad, .function]))
        await expect("the arrow key goes to the next one", { m.picked != nil && m.picked != first })
        await key(5, [.command, .shift])
        await expect("⇧⌘G goes back", { m.picked == first })

        // By itself
        await type("quillfeather", w)
        await expect("a word that is nowhere", { m.answer?.hits.contains { $0.hasWords } == false })
        Demo.write(Demo.work.appendingPathComponent("New note.txt"), Data("The quillfeather lamp is on order.".utf8))
        await expect("a new file comes into the open search by itself", 25) { m.answer?.hits.first?.name == "New note.txt" }
        try? FileManager.default.removeItem(at: Demo.work.appendingPathComponent("New note.txt"))
        await expect("and goes when it is deleted", 25) { m.answer?.hits.contains { $0.hasWords } == false }

        // Pictures
        await type("Carriage", w)
        await expect("the words in a screenshot", 100) { m.answer?.hits.first?.name == "Train ticket.png" }

        // Any size
        for s in Section.allCases {
            m.section = s
            for step in 0..<40 { w.setContentSize(NSSize(width: 940 + step * 37 % 800, height: 620 + step * 53 % 600)); try? await Task.sleep(for: .milliseconds(10)) }
            for x in 0..<30 { w.setContentSize(NSSize(width: 1_150 + x * 2, height: 640 + x)); try? await Task.sleep(for: .milliseconds(8)) }
        }
        w.setContentSize(NSSize(width: 1_200, height: 740))
        say("the window takes any size", true)

        // Folders
        await key(19)
        await expect("the folders, and what was not read", { shows("Only these folders are read", w) && shows("Old scan.pdf", w) && shows("damaged", w) && shows("My passwords.txt", w) && shows("holds passwords or keys", w) })
        await press("Pause Work", w)
        await expect("a folder is paused", { control("Go on with Work", w) != nil && shows("changes are not noticed", w) })
        await press("Go on with Work", w)
        await expect("and goes on", { control("Pause Work", w) != nil })
        await press("Take Work out", w)
        await wait { w.attachedSheet != nil }
        await press("Cancel", top(w))
        await wait { w.attachedSheet == nil }
        say("Cancel keeps it", m.status.folders.count == 2)
        await press("Take Work out", w)
        await wait { w.attachedSheet != nil }
        await press("Take Out", top(w))
        await expect("a folder is taken out", { m.status.folders.count == 1 })
        await expect("and nothing of it stays on the disk", 25) { !holds(place, "lathe") && !holds(place, "Budget 2027") && !holds(place, "rubber mats") }
        say("the rest is still there", holds(place, "radiators"))

        // Settings
        await key(43)
        await expect("Settings says what is and is not protected", { shows("not encrypted by the app", w) && shows("English", w) && shows("German", w) })
        await press("Wait while on battery", w)
        await expect("the battery switch is kept", { m.engine.setting.waitsOnBattery })
        await press("Wait while on battery", w)
        await press("Pause all reading", w)
        await expect("everything pauses", { m.engine.setting.isPaused && m.status.doing == .waiting("Paused") })
        await press("Pause all reading", w)
        await press("Make Anew…", w)
        await wait { w.attachedSheet != nil }
        await press("Make Anew", top(w))
        await expect("the index is made anew", 40) { m.status.count.read >= 7 && m.status.count.waiting == 0 && m.status.doing == .resting }
        await key(18)
        await type("radiators", w)
        await expect("and finds as before", { m.answer?.hits.first?.name == "Letter to the landlord.docx" })

        // Others
        let twin = second(root)
        await expect("a second app on the same index ends at once", 15) { !twin.isRunning && twin.terminationStatus == 0 }
        let other = root.appendingPathComponent("other"), p = second(other, ["NOVRIN_CRASH": "1"])
        await expect("an app is killed while it reads", 30) { !p.isRunning && p.terminationReason == .uncaughtSignal }
        let again = Engine(place: other.appendingPathComponent("data"), program: Bundle.main.executableURL!)
        say("its index can be used again", (try? again.claim()) == true)
        let box = Box()
        again.start { box.set($0) }
        await expect("and goes on to the last file", 40) { box.last.count.read == 80 && box.last.count.all == 80 }
        say("each is found once", ((try? again.search("otterbridge").hits.filter(\.hasWords).count) ?? 0) == 80)
        again.stop()

        // Everything
        await key(43)
        await press("Delete Everything…", w)
        await wait { w.attachedSheet != nil }
        await press("Delete Everything", top(w))
        await expect("everything is deleted", 15) { m.status.folders.isEmpty && !holds(place, "radiators") && !holds(place, "Papers") && !holds(place, "Coast in June") }
        await key(18)
        await expect("the first page is back", { control("Pick a Folder", w) != nil && m.question.isEmpty })
        say("no file of the user was changed", stamps(Demo.papers) + stamps(Demo.work) == before)
        mayEnd = true
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        try? await Task.sleep(for: .seconds(8))
    }
    private final class Box: @unchecked Sendable { private let turn = NSLock(); private var s = RecallCore.Status(); func set(_ x: RecallCore.Status) { turn.withLock { s = x } }; var last: RecallCore.Status { turn.withLock { s } } }
}
#endif
