import NovrinUI
import RecallCore
import SwiftUI

struct RootView: View {
    @Bindable var model: RecallModel
    @State private var width = 1200.0
    private static let sections = Section.allCases.map { AppSection($0.rawValue, $0.title, emblem: $0.emblem, palette: $0.palette, atBottom: $0 == .settings) }
    var body: some View {
        Shell(Self.sections, current: Binding { model.section.rawValue } set: { model.section = Section(rawValue: $0) ?? .search }, compact: model.section == .search && !model.status.folders.isEmpty && width < 1180) { id in
            VStack(spacing: 10) {
                if let p = model.problem ?? model.status.trouble { Banner(text: p) }
                if let n = model.status.news { Banner(text: n) { model.engine.forgetNews() } }
                ForEach(Array(model.messages.enumerated()), id: \.offset) { n, t in Banner(text: t) { if model.messages.indices.contains(n) { model.messages.remove(at: n) } } }
                Group {
                    switch Section(rawValue: id) ?? .search {
                    case .search: SearchPage(model: model)
                    case .folders: FoldersPage(model: model)
                    case .settings: SettingsPage(model: model)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .environment(\.skin, model.isLight ? .light : .dark)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}
