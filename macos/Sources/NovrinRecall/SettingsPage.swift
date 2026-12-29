import NovrinUI
import RecallCore
import SwiftUI

struct SettingsPage: View {
    let model: RecallModel
    @State private var asks: Ask?
    @Environment(\.skin) private var skin
    enum Ask: String, Identifiable { case anew, delete; var id: String { rawValue } }
    static let never = ["Passwords, keys and wallets: files whose name looks like it, such as .env, .pem or “passwords”, and texts with a private key in them", "Hidden files and folders", "Mail, browser data, photo libraries and folders of programs", "Links that lead out of a folder, and other disks inside it", "Files that are only in iCloud: they are not downloaded"]
    private func quality(_ l: RecallCore.Status.Language) -> String {
        switch l.quality {
        case .good: "By words and by meaning"
        case .fair: "By words and by meaning; meaning is weaker than in English"
        case .unmeasured: "By words and by meaning; how well meaning works was not measured"
        case .none: "By words only"
        }
    }
    var body: some View {
        Scroll(title: "Settings") {
            Pane(title: "Keeping up to date") {
                SettingLine(title: "Wait while on battery", note: "New files are read when the power adapter is in. Also waits in Low Power Mode.") { Toggle("Wait while on battery", isOn: Binding { model.setting.waitsOnBattery } set: { x in model.set { $0.waitsOnBattery = x } }).toggleStyle(.switch).labelsHidden() }
                SettingLine(title: "Pause all reading", note: "What was read before can still be found.") { Toggle("Pause all reading", isOn: Binding { model.setting.isPaused } set: { x in model.set { $0.isPaused = x } }).toggleStyle(.switch).labelsHidden() }
                Note("The app works only while it is open. It does not start by itself.")
            }
            Pane(title: "Languages in your files") {
                if model.status.languages.isEmpty { Note("They are shown here when the first files have been read.") }
                ForEach(model.status.languages.prefix(12)) { l in
                    HStack(alignment: .firstTextBaseline) { Text(verbatim: Locale(identifier: "en").localizedString(forIdentifier: l.id) ?? l.id).font(.system(size: 14, weight: .medium)).frame(width: 150, alignment: .leading); Note(quality(l)) }
                }
                Note("Meaning is compared by language tools that are part of macOS. A file is found by meaning only when question and file are in the same language. Such results are guesses: in our tests the right file was among the first five for 87 of 100 questions in English, and for 75 to 95 of 100 in German, French, Spanish and Japanese, in a small collection. Among thousands of files it is less often.")
            }
            Pane(title: "Your privacy") {
                Hint(text: "The index holds the text of your documents. It stays on this Mac, in the app’s own folder that only your account can open. Time Machine and Spotlight leave it out.", isBad: false)
                Hint(text: "It is not encrypted by the app. Only FileVault protects it, if it is on for this Mac. Programs that you run could read it, as they could read your documents.", isBad: true)
                Note("The app has no access to the network and sends nothing anywhere. It does not keep what you search for.")
                Text("Never read").font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                ForEach(Self.never, id: \.self) { t in HStack(alignment: .firstTextBaseline, spacing: 8) { Image(systemName: "nosign").font(.system(size: 11)).foregroundStyle(skin.soft).accessibilityHidden(true); Note(t) } }
            }
            Pane(title: "The index") {
                SettingLine(title: "Make the index anew", note: "Reads every file again. The index takes \(Int64(model.size).formatted(.byteCount(style: .file))).") { Button("Make Anew…") { asks = .anew }.modifier(PaneButton()).disabled(model.status.folders.isEmpty) }
                SettingLine(title: "Delete everything", note: "Deletes the index and the list of folders. Your files stay as they are.") { Button("Delete Everything…") { asks = .delete }.modifier(PaneButton()) }
            }
            Note("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")").environment(\.skin, .dark)
        }
        .onAppear { model.refresh() }
        .alert(asks == .anew ? "Make the index anew?" : "Delete everything the app knows?", isPresented: Binding { asks != nil } set: { if !$0 { asks = nil } }, presenting: asks) { a in
            Button(a == .anew ? "Make Anew" : "Delete Everything", role: .destructive) { if a == .anew { model.makeAnew() } else { model.deleteEverything() } }
            Button("Cancel", role: .cancel) {}
        } message: { a in Text(a == .anew ? "Until all files are read again, not everything can be found." : "The index and the list of folders are deleted. Your files stay as they are.") }
    }
}
