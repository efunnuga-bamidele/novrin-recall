import AppKit
import NovrinKit
import NovrinUI
import RecallCore
import SwiftUI

// Before anything of the app: this is the locked helper
if CommandLine.arguments.dropFirst().first == Reader.word { Reader.serve() }

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let call = Notification.Name("org.novrin.recall.show")
    let model: RecallModel
    private var appearance: NSKeyValueObservation?
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Recall", content: RootView(model: model))
        // What was found is not kept by the Mac as a picture of the window
        w.isRestorable = false
        return w
    }()

    override init() {
        // Whatever is written is for this user alone
        umask(0o077)
        var folder = AppFolder(app: "Novrin Recall")
        #if DEBUG
        // A debug build without a folder of its own never opens the real index
        if let own = Demo.folder { folder = own } else if ProcessInfo.processInfo.environment["NOVRIN_DATA"]?.isEmpty != false { print("A debug build needs NOVRIN_DATA, NOVRIN_DEMO, NOVRIN_SNAPSHOT or NOVRIN_SELFTEST."); exit(2) }
        #endif
        let engine = Engine(place: folder.url, program: Bundle.main.executableURL!)
        model = RecallModel(engine: engine)
        do {
            if try !engine.claim() {
                DistributedNotificationCenter.default().postNotificationName(Self.call, object: folder.url.path, userInfo: nil, deliverImmediately: true)
                exit(0)
            }
            super.init()
            model.start()
        } catch {
            super.init()
            model.problem = "The folder of the app cannot be used: \(error.localizedDescription)"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["NOVRIN_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        #endif
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [model] app, _ in
            MainActor.assumeIsolated { model.isLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
        }
        #if DEBUG
        Demo.fill(model)
        if Snapshot.runIfAsked(self) || SelfTest.runIfAsked(self) { return }
        #endif
        DistributedNotificationCenter.default().addObserver(forName: Self.call, object: model.engine.place.path, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.window.makeKeyAndOrderFront(nil); self?.window.orderFrontRegardless(); NSApp.activate() } }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        model.engine.stop()
        #if DEBUG
        Demo.cleanUp()
        #endif
    }

    private func menu() -> NSMenu {
        func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let h = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            h.submenu = m
            return h
        }
        let m = model
        var isFree: Bool { window.attachedSheet == nil }
        func hit(_ go: @escaping @MainActor (Hit) -> Void) -> @MainActor () -> Void { { [weak self] in if self?.window.attachedSheet == nil, m.section == .search, let h = m.hit { go(h) } } }
        let file = holder("File", [
            ActionItem("Add Folder…", key: "o", [.command, .shift]) { [weak self] in if self?.window.attachedSheet == nil { m.pick() } }, .separator(),
            ActionItem("Open", key: "o", run: hit { m.open($0) }),
            ActionItem("Show in Finder", key: "r", run: hit { m.open($0, inFinder: true) }),
            ActionItem("More Like This", key: "l", run: hit { m.showLike($0) }),
        ])
        let view = holder("View", Section.allCases.enumerated().map { n, s in ActionItem(s.title, key: s == .settings ? "," : "\(n + 1)") { [weak self] in if self?.window.attachedSheet == nil { m.section = s } } } + [
            .separator(), ActionItem("Find", key: "f") { [weak self] in if self?.window.attachedSheet == nil { m.section = .search; m.wantsSearch += 1 } },
            ActionItem("Next Result", key: "g") { if m.section == .search { m.move(1) } }, ActionItem("Previous Result", key: "g", [.command, .shift]) { if m.section == .search { m.move(-1) } },
        ])
        return MainMenu.make(app: "Novrin Recall", extra: [file, view])
    }
}

IconExport.runIfAsked(emblem: .app, palette: .violet)
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
