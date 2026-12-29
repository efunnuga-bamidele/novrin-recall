import AppKit
import RecallCore
import SwiftUI

/// The days a file was last changed.
enum Span: String, CaseIterable, Identifiable {
    case any, week, month, year, older, between
    var id: String { rawValue }
    var title: String { switch self { case .any: "Any time"; case .week: "Last 7 days"; case .month: "Last 30 days"; case .year: "Last 12 months"; case .older: "Older than 12 months"; case .between: "Between two days" } }
}

@MainActor @Observable final class RecallModel {
    @ObservationIgnored let engine: Engine
    var section = Section.search
    var isLight = false
    private(set) var status = RecallCore.Status()
    var messages: [String] = []
    /// Set when the folder of the app cannot be used at all.
    var problem: String?

    // Searching
    var question = "" { didSet { if question != oldValue { like = nil; look(after: 0.15) } } }
    var kinds: Set<Kind> = [] { didSet { if kinds != oldValue { look() } } }
    var folder: String? { didSet { if folder != oldValue { look() } } }
    var span = Span.any { didSet { if span != oldValue { look() } } }
    var from = Calendar.current.date(byAdding: .month, value: -1, to: .now)! { didSet { if span == .between { look() } } }
    var to = Date.now { didSet { if span == .between { look() } } }
    /// Files like this one are shown.
    private(set) var like: Hit?
    private(set) var answer: Answer?
    private(set) var isLooking = false
    private(set) var searchProblem: String?
    var picked: Int64? { didSet { if picked != oldValue { show() } } }
    private(set) var preview: Preview?
    private(set) var previewProblem: String?
    var wantsSearch = 0
    // Folders
    private(set) var unread: [Unread] = []
    private(set) var size = 0
    private(set) var setting = Settings()
    /// Opens a file or shows it in the Finder; the self-test puts its own here.
    @ObservationIgnored var hand: (URL, Bool) -> Void = { u, isFinder in if isFinder { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { NSWorkspace.shared.open(u) } }

    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var showing = 0
    @ObservationIgnored private var last = Date.distantPast
    @ObservationIgnored private var waits: Task<Void, Never>?
    @ObservationIgnored private var again: Task<Void, Never>?
    // Each on a queue of its own, so that a slow page does not hold up a search
    @ObservationIgnored private let searching = DispatchQueue(label: "org.novrin.recall.search", qos: .userInitiated)
    @ObservationIgnored private let viewing = DispatchQueue(label: "org.novrin.recall.view", qos: .userInitiated)
    @ObservationIgnored private let working = DispatchQueue(label: "org.novrin.recall.work", qos: .userInitiated)

    init(engine: Engine) { self.engine = engine }
    func start() {
        engine.start { [weak self] s in DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(s) } } }
        setting = engine.setting
    }
    private func take(_ s: RecallCore.Status) {
        let old = status
        status = s
        if let f = folder, !s.folders.contains(where: { $0.id == f }) { folder = nil }
        if old.count != s.count || old.doing != s.doing, section != .search { refresh() }
        // What came in meanwhile can be an answer too
        guard old.count != s.count || old.folders.map(\.id) != s.folders.map(\.id) || (old.open > 0) != (s.open > 0), answer != nil, again == nil else { return }
        again = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.05, 1.5 - Date.now.timeIntervalSince(self?.last ?? .distantPast))))
            self?.again = nil
            self?.look(isQuiet: true)
        }
    }
    func refresh() {
        let engine = engine
        working.async {
            let u = (try? engine.unread()) ?? [], n = engine.size
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in if self?.unread != u { self?.unread = u }; self?.size = n } }
        }
    }
    func say(_ e: any Error) { if !messages.contains(e.localizedDescription) { messages.append(e.localizedDescription) } }

    // MARK: Searching

    var filter: Filter {
        let c = Calendar.current, now = Date.now
        func ago(_ p: Calendar.Component, _ n: Int) -> Date { c.date(byAdding: p, value: -n, to: now)! }
        let days: (Date?, Date?) = switch span {
        case .any: (nil, nil)
        case .week: (ago(.day, 7), nil)
        case .month: (ago(.day, 30), nil)
        case .year: (ago(.year, 1), nil)
        case .older: (nil, ago(.year, 1))
        case .between: (c.startOfDay(for: min(from, to)), c.date(byAdding: .day, value: 1, to: c.startOfDay(for: max(from, to))))
        }
        return Filter(kinds: kinds, folder: folder, since: days.0, until: days.1)
    }
    func clearFilter() { (kinds, folder, span) = ([], nil, .any) }
    private var hasQuestion: Bool { !question.allSatisfy(\.isWhitespace) }

    func look(after wait: Double = 0, isQuiet: Bool = false) {
        waits?.cancel()
        turn += 1
        guard hasQuestion || like != nil else { answer = nil; picked = nil; isLooking = false; searchProblem = nil; return }
        if !isQuiet { isLooking = true }
        let turn = turn
        waits = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled, turn == self.turn else { return }
            let (q, f, l, engine) = (question, filter, like, engine)
            searching.async {
                let r = Result { if let l { try engine.like(l.id, f) } else { try engine.search(q, f) } }
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.take(r, turn, isQuiet) } }
            }
        }
    }
    private func take(_ r: Result<Answer, any Error>, _ t: Int, _ isQuiet: Bool) {
        guard t == turn else { return }
        last = .now
        isLooking = false
        switch r {
        case .success(let a):
            searchProblem = nil
            if a.hits != answer?.hits || a.isWordsOnly != answer?.isWordsOnly || answer == nil { answer = a }
            if !isQuiet || !a.hits.contains(where: { $0.id == picked }) { let old = picked; picked = a.hits.first?.id; if old == picked { show() } }
        case .failure(let e): searchProblem = e.localizedDescription; answer = Answer()
        }
    }
    var hit: Hit? { answer?.hits.first { $0.id == picked } }
    func move(_ by: Int) {
        guard let all = answer?.hits, !all.isEmpty else { return }
        let n = all.firstIndex { $0.id == picked } ?? -1
        picked = all[max(0, min(all.count - 1, n + by))].id
    }
    func showLike(_ h: Hit) { like = h; picked = nil; look() }
    func endLike() { let old = like?.id; like = nil; look(); picked = old }
    /// The page or text of the picked file.
    private func show() {
        showing += 1
        previewProblem = nil
        guard let h = hit else { preview = nil; return }
        let (mine, engine, q) = (showing, engine, like == nil ? question : "")
        // The old page stays until the new one is there; when that takes long, nothing is better than the wrong one
        Task { [weak self] in try? await Task.sleep(for: .milliseconds(250)); if let self, showing == mine, previewID != h.id { preview = nil } }
        viewing.async { [weak self] in
            // Someone going through the list with the arrow keys only wants the last one
            guard DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { self?.showing == mine } }) else { return }
            let r = Result { try engine.preview(h, question: q, width: 1_500) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.showing == mine else { return }
                self.previewID = h.id
                switch r { case .success(let p): self.preview = p; case .failure(let e): self.preview = nil; self.previewProblem = e.localizedDescription }
            } }
        }
    }
    @ObservationIgnored private var previewID: Int64?
    func open(_ h: Hit, inFinder: Bool = false) {
        let engine = engine
        working.async {
            let r = Result { try engine.find(h) }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in switch r { case .success(let u): self?.hand(u, inFinder); case .failure(let e): self?.say(e) } } }
        }
    }
    func folderName(_ id: String) -> String { status.folders.first { $0.id == id }?.folder.name ?? "" }

    // MARK: Folders and settings

    func pick() {
        let p = NSOpenPanel()
        (p.canChooseDirectories, p.canChooseFiles, p.allowsMultipleSelection) = (true, false, true)
        (p.prompt, p.message) = ("Add", "Pick the folders to search. Everything else is left alone.")
        guard let w = NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        p.beginSheetModal(for: w) { [weak self] r in if r == .OK { self?.add(p.urls) } }
    }
    func add(_ urls: [URL]) { work { e in for u in urls { try e.add(u) } } }
    func pause(_ f: Folder) { work { try $0.pause(f.id, !f.isPaused) } }
    func takeOut(_ f: Folder) { answer = nil; preview = nil; picked = nil; work { try $0.remove(f.id) }; look() }
    func set(_ change: (inout Settings) -> Void) { var s = setting; change(&s); setting = s; let new = s; work { try $0.set(new) } }
    func makeAnew() { work { try $0.makeAnew() } }
    func deleteEverything() { (question, like, answer, preview, picked, folder, unread) = ("", nil, nil, nil, nil, nil, []); work { try $0.deleteEverything() } }
    func lookAgain() { work { $0.lookAgain() } }
    /// Also a folder on a server that does not answer must not stop the window.
    private func work(_ body: @escaping @Sendable (Engine) throws -> Void) {
        let engine = engine
        working.async { do { try body(engine) } catch { DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.say(error) } } } }
    }

    // MARK: Words for what goes on

    var doing: String {
        switch status.doing {
        case .starting: "Starting"
        case .resting: "Up to date"
        case .listing: "Looking through your folders"
        case .reading(let n): "Reading “\(n)”"
        case .learning: "Working out what the texts mean"
        case .preparing: "macOS gets its text recognition ready. This takes a minute or two, once."
        case .deleting: "Deleting"
        case .waiting(let w): w
        }
    }
    var progress: Double? { let c = status.count; return c.waiting > 0 && c.all > 0 ? Double(c.all - c.waiting) / Double(c.all) : nil }
}
