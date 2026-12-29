import NovrinUI
import RecallCore
import SwiftUI
import UniformTypeIdentifiers

extension Kind {
    var icon: String { switch self { case .pdf: "doc.richtext"; case .document: "doc.text"; case .text: "text.alignleft"; case .table: "tablecells"; case .slides: "rectangle.on.rectangle"; case .web: "globe"; case .picture: "photo" } }
    /// One of them.
    var one: String { switch self { case .pdf: "PDF"; case .document: "Document"; case .text: "Text"; case .table: "Table"; case .slides: "Slides"; case .web: "Web page"; case .picture: "Picture" } }
}
extension Hit {
    var why: [(String, String)] {
        var out: [(String, String)] = []
        if hasWords { out.append(isName ? ("In the name", "textformat") : ("Same words", "text.magnifyingglass")) }
        if hasMeaning { out.append(("Similar meaning", "sparkle.magnifyingglass")) }
        return out
    }
    var place: String { page == 0 ? "" : kind == .slides ? "Slide \(page)" : kind == .table ? label.map { "Sheet “\($0)”" } ?? "Sheet \(page)" : "Page \(page)" }
}

struct SearchPage: View {
    @Bindable var model: RecallModel
    @FocusState private var isTyping: Bool
    @Environment(\.skin) private var skin
    var body: some View {
        if model.status.folders.isEmpty, model.status.doing != .starting {
            IntroPage(.app, title: "Novrin Recall", tagline: "Find your documents and screenshots by what they say and what they mean.", features: ["Reads only the folders you pick", "Never changes a file", "Everything stays on this Mac"]) {
                GoButton("Pick a Folder") { model.pick() }.padding(.top, 14)
            }
        } else {
            VStack(spacing: 12) {
                field
                filters
                results.frame(maxHeight: .infinity)
                StatusLine(model: model)
            }
            .padding(.horizontal, 24).padding(.bottom, 14)
        }
    }
    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(skin.soft).accessibilityHidden(true)
            TextField("Search", text: $model.question, prompt: Text("Words, or a question in your own words").foregroundStyle(skin.soft))
                .textFieldStyle(.plain).font(.system(size: 18)).focused($isTyping).accessibilityLabel("Search")
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.escape) { if model.question.isEmpty { return .ignored }; model.question = ""; return .handled }
                .onSubmit { if let h = model.hit { model.open(h) } }
            if model.isLooking { ProgressView().controlSize(.small) }
            if !model.question.isEmpty {
                Button { model.question = ""; isTyping = true } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(skin.soft) }.buttonStyle(.plain).help("Clear").accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 16).frame(height: 48).modifier(PaneBack())
        .onAppear { isTyping = true }
        .onChange(of: model.wantsSearch) { isTyping = true }
    }
    private var filters: some View {
        HStack(spacing: 6) {
            ForEach(Kind.allCases, id: \.self) { k in
                let on = model.kinds.contains(k)
                Button { if on { model.kinds.remove(k) } else { model.kinds.insert(k) } } label: {
                    Text(verbatim: k.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 26)
                        .foregroundStyle(on ? Color(hex: 0x1D0F6B) : .white).background(on ? .white : .white.opacity(0.16), in: .capsule)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).accessibilityLabel(k.title)
            }
            Spacer(minLength: 4)
            if model.status.folders.count > 1 {
                Picker("Folder", selection: $model.folder) {
                    Text("All folders").tag(String?.none)
                    ForEach(model.status.folders) { Text(verbatim: $0.folder.name).tag(String?.some($0.id)) }
                }.labelsHidden().frame(maxWidth: 150).accessibilityLabel("Folder")
            }
            Picker("Changed", selection: $model.span) { ForEach(Span.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(maxWidth: 160).accessibilityLabel("When it was changed")
        }
        .overlay(alignment: .bottomTrailing) {
            if model.span == .between {
                HStack(spacing: 6) {
                    DatePicker("From", selection: $model.from, displayedComponents: .date).labelsHidden().accessibilityLabel("From")
                    Text("to")
                    DatePicker("To", selection: $model.to, displayedComponents: .date).labelsHidden().accessibilityLabel("To")
                }
                .padding(8).modifier(PaneBack()).shadow(radius: 8).offset(y: 46)
            }
        }
        .zIndex(1)
    }
    @ViewBuilder private var results: some View {
        if let p = model.searchProblem { Empty(icon: "exclamationmark.triangle", title: "The search did not work", text: p) } else if let a = model.answer {
            if a.hits.isEmpty { nothing(a) } else {
                GeometryReader { g in
                    let left = min(520, max(320, g.size.width * 0.46))
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) { head(a); HitList(model: model, hits: a.hits, width: left) }.frame(width: left)
                        PreviewPane(model: model)
                    }
                }
            }
        } else {
            let n = model.status.count.read
            Empty(icon: "text.magnifyingglass", title: n == 0 ? "Nothing has been read yet" : "\(n.formatted()) \(n == 1 ? "file" : "files") can be found", text: "Type words that stand in a file, or describe what it is about. Put words in “quotation marks” when they have to stand exactly so.")
        }
    }
    @ViewBuilder private func head(_ a: Answer) -> some View {
        if let l = model.like {
            HStack {
                Text(verbatim: "Like “\(l.name)”").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Back") { model.endLike() }.buttonStyle(.chip)
            }
        } else {
            let sure = a.hits.count(where: \.hasWords)
            Text(verbatim: sure == 0 ? "No file has these words. These are the nearest in meaning, and may not fit." : a.isWordsOnly ? "Found by words only. In this language the app cannot compare meanings." : "\(a.hits.count) \(a.hits.count == 1 ? "file" : "files")")
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        }
    }
    private func nothing(_ a: Answer) -> some View {
        VStack(spacing: 14) {
            Empty(icon: "magnifyingglass", title: model.like == nil ? "Nothing found" : "No file is much like it",
                  text: model.like != nil ? (a.isEarly ? "What this file means is still being worked out. Try again in a moment." : a.isWordsOnly ? "It has too little text to compare, or its language can only be searched by words." : model.filter.isEmpty ? "The other files are about something else." : "The filters above may hide some.") : (a.isWordsOnly ? "In this language the app can only look for the same words. " : "") + (model.status.count.waiting > 0 ? "\(model.status.count.waiting.formatted()) files are still to be read. " : "") + (model.filter.isEmpty ? "Try other words." : "The filters above may hide it."))
            HStack {
                if !model.filter.isEmpty { Button("Clear Filters") { model.clearFilter() }.buttonStyle(.chip) }
                if model.like != nil { Button("Back") { model.endLike() }.buttonStyle(.chip) }
            }
            Spacer()
        }
    }
}
struct Empty: View {
    let icon: String, title: String, text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 40, weight: .light)).foregroundStyle(.white.opacity(0.85)).accessibilityHidden(true)
            Text(verbatim: title).font(.system(size: 20, weight: .medium)).accessibilityAddTraits(.isHeader)
            Text(verbatim: text).font(.system(size: 14)).foregroundStyle(Tone.secondary).multilineTextAlignment(.center).frame(width: 440).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}
private struct HitList: View {
    let model: RecallModel, hits: [Hit], width: Double
    var body: some View {
        ScrollViewReader { r in
            ScrollView {
                LazyVStack(spacing: 8) { ForEach(hits) { h in HitRow(model: model, hit: h, isPicked: model.picked == h.id).frame(width: width) } }.frame(width: width).padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .clipShape(.rect(cornerRadius: 14))
            .onChange(of: model.picked) { _, id in if let id { r.scrollTo(id) } }
        }
        .accessibilityLabel("Results")
    }
}
private struct HitRow: View {
    let model: RecallModel, hit: Hit, isPicked: Bool
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    private var place: String { ([model.folderName(hit.folder)] + hit.path.split(separator: "/").dropLast().map(String.init)).joined(separator: " › ") }
    var body: some View {
        let s = Snippet(hit.passage, marks: hit.marks, related: hit.related, most: 200)
        Button { model.picked = hit.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: hit.kind.icon).font(.system(size: 13)).foregroundStyle(skin.accent(palette)).frame(width: 18)
                    Text(verbatim: hit.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !hit.place.isEmpty { Text(verbatim: hit.place).font(.system(size: 12, weight: .medium)).foregroundStyle(skin.soft).lineLimit(1).frame(maxWidth: 130, alignment: .trailing).fixedSize() }
                }
                if !s.text.isEmpty { Text(marked(s.text, s.marks, s.related, skin)).font(.system(size: 13)).lineSpacing(2).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 10) {
                    ForEach(hit.why, id: \.0) { w in Label(w.0, systemImage: w.1).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(skin.accent(palette)).fixedSize() }
                    Spacer(minLength: 0)
                    Text(verbatim: place).font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.head)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(PaneBack())
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(isPicked ? palette.bright : .clear, lineWidth: 2.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.open(hit) })
        .contextMenu { Button("Open") { model.open(hit) }; Button("Show in Finder") { model.open(hit, inFinder: true) }; Button("More Like This") { model.showLike(hit) } }
        .accessibilityLabel([hit.name, hit.place, hit.why.map(\.0).joined(separator: " and "), s.text].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
private struct PreviewPane: View {
    let model: RecallModel
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let h = model.hit {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: h.name).font(.system(size: 15, weight: .semibold)).lineLimit(2).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    Text(verbatim: [h.kind.one, h.place, "changed " + h.changed.formatted(date: .abbreviated, time: .omitted)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1)
                    ViewThatFits(in: .horizontal) { buttons(h, isShort: false); buttons(h, isShort: true) }
                }
                .padding(14)
                Rectangle().fill(skin.faint).frame(height: 1)
                content(h).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).modifier(PaneBack())
        .accessibilityElement(children: .contain).accessibilityLabel("Preview")
    }
    private func buttons(_ h: Hit, isShort: Bool) -> some View {
        HStack(spacing: 8) {
            Button("Open") { model.open(h) }.buttonStyle(MainButton())
            Button(isShort ? "Finder" : "Show in Finder") { model.open(h, inFinder: true) }.modifier(PaneButton()).accessibilityLabel("Show in Finder")
            Button(isShort ? "Like This" : "More Like This") { model.showLike(h) }.modifier(PaneButton()).accessibilityLabel("More Like This")
        }.fixedSize()
    }
    @ViewBuilder private func content(_ h: Hit) -> some View {
        switch model.preview {
        case .picture(let d):
            if let i = NSImage(data: d) {
                SteadyScroll(side: 12) { w in
                    Image(nsImage: i).resizable().frame(width: w, height: w * i.size.height / max(1, i.size.width)).clipShape(.rect(cornerRadius: 6)).padding(.top, 12)
                        .accessibilityLabel("\(h.place.isEmpty ? "The picture" : h.place) of \(h.name). \(h.passage)")
                }
            }
        case .text(let all):
            if all.isEmpty { VStack { Note("There is no text to show.") }.padding(20) } else {
                ScrollViewReader { r in
                    SteadyScroll(side: 16) { w in
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(all.enumerated()), id: \.offset) { n, p in
                                Text(marked(p.text, p.marks, p.isFound ? h.related : [], skin)).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled).frame(width: w - 10, alignment: .leading)
                                    .padding(.leading, 10).overlay(alignment: .leading) { if p.isFound { RoundedRectangle(cornerRadius: 2).fill(skin.accent(.violet)).frame(width: 3) } }.id(n)
                            }
                        }.padding(.top, 14)
                    }
                    .onAppear { jump(r, all) }.onChange(of: all) { jump(r, all) }
                }
            }
        case nil: VStack { if let p = model.previewProblem { Hint(text: p) } else { ProgressView().controlSize(.small) } }.padding(20)
        }
    }
    private func jump(_ r: ScrollViewProxy, _ all: [Piece]) { if let n = all.firstIndex(where: \.isFound) { DispatchQueue.main.async { r.scrollTo(n, anchor: .center) } } }
}
/// What the app is doing, in one line.
struct StatusLine: View {
    let model: RecallModel
    var hasLink = true
    var body: some View {
        let c = model.status.count
        HStack(spacing: 10) {
            Image(systemName: model.status.doing == .resting ? "checkmark.circle" : "clock").accessibilityHidden(true)
            Text(verbatim: model.doing).lineLimit(1).truncationMode(.middle)
            if let p = model.progress { ProgressView(value: p).frame(width: 110).tint(.white).accessibilityLabel("Progress"); Text(verbatim: "\((c.all - c.waiting).formatted()) of \(c.all.formatted())").monospacedDigit().fixedSize() }
            Spacer(minLength: 0)
            if hasLink, c.failed + c.leftOut > 0 { Button("\((c.failed + c.leftOut).formatted()) not read") { model.section = .folders }.buttonStyle(.plain).underline().fixedSize() }
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85)).frame(height: 20)
    }
}
