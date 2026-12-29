import NovrinUI
import RecallCore
import SwiftUI

struct FoldersPage: View {
    let model: RecallModel
    @State private var leaving: Folder?
    @Environment(\.skin) private var skin
    var body: some View {
        Scroll(title: "Folders", note: "Only these folders are read, and never changed.") {
            HStack { Button("Add Folder…") { model.pick() }.buttonStyle(MainButton()); Button("Look Again") { model.lookAgain() }.buttonStyle(.chip).disabled(model.status.folders.isEmpty); Spacer() }
            ForEach(model.status.folders) { line in FolderPane(model: model, line: line) { leaving = line.folder } }
            if model.status.folders.isEmpty { Pane { Note("No folder yet. Pick one, and the files in it can be found.") } } else { StatusLine(model: model, hasLink: false).padding(.horizontal, 4) }
            if !model.unread.isEmpty { UnreadPane(model: model) }
        }
        .onAppear { model.refresh() }
        .alert("Take “\(leaving?.name ?? "")” out?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, presenting: leaving) { f in
            Button("Take Out", role: .destructive) { model.takeOut(f) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Everything the app knows about the files in it is deleted. The files themselves stay as they are.") }
    }
}
private struct FolderPane: View {
    let model: RecallModel, line: RecallCore.Status.Line
    let takeOut: () -> Void
    @Environment(\.skin) private var skin
    private var numbers: String {
        let c = line.count
        if line.isUnknown, c.all == 0 { return "Not looked at yet" }
        return ["\(c.read.formatted()) of \(c.all.formatted()) files read", c.failed > 0 ? "\(c.failed.formatted()) could not be read" : "", c.leftOut > 0 ? "\(c.leftOut.formatted()) left out" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        let f = line.folder
        Pane {
            HStack(spacing: 12) {
                Image(systemName: f.isPaused ? "pause.circle" : "folder").font(.system(size: 22, weight: .light)).foregroundStyle(skin.accent(.teal)).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: f.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: (f.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.middle)
                    Note(numbers)
                }
                Spacer(minLength: 8)
                Button(f.isPaused ? "Go On" : "Pause") { model.pause(f) }.modifier(PaneButton()).accessibilityLabel(f.isPaused ? "Go on with \(f.name)" : "Pause \(f.name)")
                Button("Take Out…", action: takeOut).modifier(PaneButton()).accessibilityLabel("Take \(f.name) out")
            }
            if line.count.waiting > 0, line.count.all > 0 { ProgressView(value: Double(line.count.all - line.count.waiting), total: Double(line.count.all)).accessibilityLabel("Progress of \(f.name)") }
            if f.isPaused { Hint(text: "Paused. What was read before can still be found; changes are not noticed.", isBad: false) }
            if let t = line.trouble { Hint(text: t) }
        }
    }
}
/// Files that are not in the index, by the reason.
private struct UnreadPane: View {
    let model: RecallModel
    @State private var open: Set<String> = []
    private var groups: [(String, [Unread])] { Dictionary(grouping: model.unread, by: \.reason).sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key } }
    var body: some View {
        Pane(title: "Not read, or only in part") {
            ForEach(groups, id: \.0) { reason, all in
                let most = open.contains(reason) ? 200 : 4
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: reason).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    ForEach(all.prefix(most)) { u in Text(verbatim: u.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle).help(u.path) }
                    if all.count > most {
                        if most == 4 { Button("Show \(min(200, all.count) - 4) more") { open.insert(reason) }.modifier(PaneButton()) } else { Note("and \((all.count - most).formatted()) more") }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}
