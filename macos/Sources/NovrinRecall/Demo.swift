#if DEBUG
import AppKit
import NovrinKit
import RecallCore

/// `NOVRIN_DEMO=1`, a picture or the self-test: invented documents in a folder of their own. Nothing real is read.
@MainActor enum Demo {
    private static let e = ProcessInfo.processInfo.environment
    private static let base: URL? = {
        if let own = SelfTest.folder { return own }
        guard e["NOVRIN_DEMO"] != nil || e["NOVRIN_SNAPSHOT"] != nil else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("novrin-recall-demo-\(getpid())", isDirectory: true)
    }()
    static let folder: AppFolder? = base.map { AppFolder(url: $0.appendingPathComponent("data", isDirectory: true)) }
    static var papers: URL { base!.appendingPathComponent("Papers", isDirectory: true) }
    static var work: URL { base!.appendingPathComponent("Work", isDirectory: true) }
    /// Only ever the folder made above.
    static func cleanUp() { if SelfTest.folder == nil, let b = base, b.lastPathComponent.hasPrefix("novrin-recall-demo-") { try? FileManager.default.removeItem(at: b) } }
    static func write(_ u: URL, _ d: Data) {
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! d.write(to: u)
    }
    static func makeFiles(pictures: Bool) {
        func p(_ n: String, _ d: Data) { write(papers.appendingPathComponent(n), d) }
        func w(_ n: String, _ d: Data) { write(work.appendingPathComponent(n), d) }
        p("House/Roof repair quote.pdf", Samples.pdf(["Hillside Roofers\n\nQuote for the repair of the roof at 12 Orchard Lane.\n\nWe replace forty broken tiles, seal the edge around the chimney and clean the gutters.", "Costs\n\nTiles and felt 640.00\nWork, two days 880.00\nScaffold 300.00\n\nThe quote is valid for thirty days. The work can begin in the second week of March."]))
        p("House/Letter to the landlord.docx", Samples.docx(["Dear Ms Falk,", "Since Monday the radiators in our flat have stayed cold, and there is no hot water in the mornings. Please send someone to look at the boiler this week.", "Kind regards, Jonas Reed"]))
        p("Kitchen/Sourdough.md", Data("# Sourdough\n\nFeed the starter the evening before. Mix flour, water and salt, then let the dough rest for four hours and fold it every thirty minutes.\n\nBake in a covered pot at 240 degrees for twenty-five minutes, then ten more without the lid.".utf8))
        p("Travel/Coast in June.txt", Data("We take the morning train to Port Ellery and stay four nights in the small hotel beside the harbour. The ferry to the lighthouse leaves at ten. Bring swimming things, sun cream and the good binoculars.".utf8))
        p("Health/Exercises for the back.pdf", Samples.pdf(["Exercises for the lower back\n\nLie on your back, bend your knees and lift your hips slowly. Hold for five breaths. Repeat ten times, morning and evening.\n\nStop when it hurts, and speak to your doctor if the pain lasts longer than two weeks."]))
        p("Garden/Tomatoes.rtf", Samples.rtf("Sow the tomatoes indoors at the end of February. Plant them out after the last frost, sixty centimetres apart, and water them at the root, never on the leaves."))
        p("Briefe/Kündigung Fitnessstudio.txt", Data("Sehr geehrte Damen und Herren, hiermit kündige ich meine Mitgliedschaft im Sportstudio zum nächstmöglichen Zeitpunkt. Bitte bestätigen Sie mir den Eingang dieses Schreibens.".utf8))
        p("Scans/Old scan.pdf", Data("%PDF-1.4 broken".utf8))
        p("My passwords.txt", Data("This must never be read: heronsecret".utf8))
        if pictures { p("Screenshots/Train ticket.png", Samples.picture("Northern Coast Railway\nTicket to Port Ellery\nSaturday 12 June, 08:42\nCarriage 4, seat 31")) }
        w("Budget 2027.xlsx", Samples.xlsx([("Plan", [["Item", "Amount"], ["Rent for the workshop", "14400"], ["New lathe", "8200"], ["Insurance", "1950"]]), ("Income", [["Month", "Sum"], ["January", "9100"]])]))
        w("Kick-off.pptx", Samples.pptx([(["The new workshop", "Goals for the first year"], nil), (["Who does what", "Mira plans the machines, Tom talks to the neighbours about the noise"], "Remember the coffee")]))
        w("Lease of the workshop.docx", Samples.docx(["Lease", "The workshop is let for five years. Either side may end the lease with six months’ notice. Machines may run between seven in the morning and eight in the evening.", "The tenant insures the machines against fire and theft."]))
        w("Minutes 3 November.md", Data("# Minutes\n\nThe neighbours complained about the noise of the saw. We agreed to stop loud work at six and to put rubber mats under the machines.".utf8))
    }
    static func fill(_ model: RecallModel) {
        guard base != nil else { return }
        let scene = e["NOVRIN_SCENE"] ?? ""
        makeFiles(pictures: SelfTest.folder != nil || scene == "picture" || e["NOVRIN_SNAPSHOT"] == nil)
        if SelfTest.folder == nil, scene != "first" { model.add([papers, work]) }
        if SelfTest.folder == nil { model.hand = { u, _ in print("would open \(u.lastPathComponent)") } }
    }
}

/// `NOVRIN_SNAPSHOT=out.png` writes a picture of the app's own window and quits. `NOVRIN_SCENE` picks what is on it, `NOVRIN_SIZE=1000x640`, `NOVRIN_LOOK=light|dark`.
@MainActor enum Snapshot {
    static func runIfAsked(_ app: AppDelegate) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        Task {
            let m = app.model, w = app.window, scene = e["NOVRIN_SCENE"] ?? "search"
            w.setFrameAutosaveName("")
            let size = e["NOVRIN_SIZE"] == "smallest" ? [w.contentMinSize.width, w.contentMinSize.height] : (e["NOVRIN_SIZE"] ?? "1200x740").split(separator: "x").compactMap { Double($0) }
            w.setContentSize(NSSize(width: size[0], height: size[1]))
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            @MainActor func wait(_ s: Double, _ check: @MainActor () -> Bool) async { let end = Date.now + s; while Date.now < end, !check() { try? await Task.sleep(for: .milliseconds(50)) } }
            if scene != "first" {
                if scene == "folders" { m.set { $0.waitsOnBattery = false } }
                await wait(scene == "picture" ? 110 : 25) { m.status.doing == .resting && m.status.count.waiting == 0 && m.status.count.all > 10 }
            }
            let ask = ["search": "roof repair", "meaning": "the heating is broken", "picture": "train ticket", "none": "xylophone zebra", "table": "insurance", "like": "noise of the machines"]
            if let q = ask[scene] { m.question = q; await wait(5) { m.answer != nil && !m.isLooking && (m.preview != nil || m.answer!.hits.isEmpty) } }
            switch scene {
            case "like": if let h = m.hit { m.showLike(h) }
            case "folders", "problem": m.section = .folders
            case "settings": m.section = .settings
            default: break
            }
            if scene == "problem" { m.messages = ["This folder belongs to macOS or to programs. Novrin Recall does not read it."]; m.pause(m.status.folders[1].folder) }
            if scene == "between" { m.question = "workshop"; m.span = .between }
            try? await Task.sleep(for: .seconds(1.2))
            if let y = e["NOVRIN_SCROLL"].flatMap(Double.init) {
                @MainActor func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
                if let s = all(w.contentView!).first(where: { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 40 }) { s.contentView.scroll(to: NSPoint(x: 0, y: y)); s.reflectScrolledClipView(s.contentView) }
                try? await Task.sleep(for: .seconds(0.4))
            }
            write(w.attachedSheet ?? w, to: path)
            m.engine.stop()
            Demo.cleanUp()
            exit(0)
        }
        return true
    }
    static func write(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
