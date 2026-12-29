import NovrinUI
import SwiftUI

extension Emblem {
    /// The app itself: a glass over lines of text, clear at 16 pixels too.
    static let app = Emblem(light: 0xD9CCFF, middle: 0x6A3FE6, dark: 0x1D0F6B, body: circle, marks: [
        .init("M108 66a40 40 0 1 0 .1 0ZM138 136l34 34", stroke: 19), .init("M92 98h32M92 116h20", stroke: 9, opacity: 0.75),
    ])
    static let search = app
    static let folders = Emblem(light: 0xB8FFF2, middle: 0x1F9C90, dark: 0x0A4650, body: square, marks: [.init("M62 84h38l14 16h64v66H62Z", stroke: 13), .init("M84 132h72", stroke: 11, opacity: 0.75)])
}
enum Section: String, CaseIterable, Identifiable {
    case search, folders, settings
    var id: String { rawValue }
    var title: String { switch self { case .search: "Search"; case .folders: "Folders"; case .settings: "Settings" } }
    var emblem: Emblem { switch self { case .search: .search; case .folders: .folders; case .settings: .settings } }
    var palette: Palette { switch self { case .search: .violet; case .folders: .teal; case .settings: .indigo } }
}
