import Foundation
import NaturalLanguage

/// Turns a text into numbers that lie close together when two texts mean something alike. Only with what macOS already has on this Mac.
final class Meaning: @unchecked Sendable {
    /// How well search by meaning works.
    public enum Quality: Sendable { case good, fair, unmeasured, none }
    private let turn = NSLock()
    private var words: [String: [Double]?] = [:]
    private lazy var english = NLEmbedding.wordEmbedding(for: .english)
    private var context: [String: NLContextualEmbedding] = [:]
    /// Takes seconds to work out, so it is done once and shared: with the other user of the models, and through the index with the next start.
    final class Centres: @unchecked Sendable {
        struct One: Codable { var text: [Double], question: [Double] }
        private let turn = NSLock()
        private var all: [String: One] = [:], save: ((Data) -> Void)?
        func open(_ d: Data?, save: @escaping (Data) -> Void) { turn.withLock { all = d.flatMap { try? JSONDecoder().decode([String: One].self, from: $0) } ?? [:]; self.save = save } }
        subscript(_ l: String) -> One? { turn.withLock { all[l] } }
        func set(_ l: String, _ o: One) { turn.withLock { all[l] = o; if let d = try? JSONEncoder().encode(all) { save?(d) } } }
    }
    private let centres: Centres
    init(_ centres: Centres = Centres()) { self.centres = centres }

    /// Texts and questions made up for this, to find out what all texts and all questions have in common for the context model.
    static let plain: [String: [String]] = [
        "en": ["The meeting starts at nine and lasts about two hours.", "Please send the signed form back to our office by Friday.", "The shop is closed on Sundays and public holidays.", "Mix the flour with the butter and bake the cake for forty minutes.", "The price includes delivery and does not change until the end of the year.", "My grandmother was born in a small town near the sea.", "The device must not get wet and should be kept away from heat.", "We thank you for your letter and are glad to answer your questions."],
        "de": ["Die Sitzung beginnt um neun Uhr und dauert etwa zwei Stunden.", "Bitte senden Sie das unterschriebene Formular bis Freitag an unser Büro zurück.", "Das Geschäft ist an Sonntagen und Feiertagen geschlossen.", "Das Mehl mit der Butter mischen und den Kuchen vierzig Minuten backen.", "Der Preis enthält die Lieferung und ändert sich bis Ende des Jahres nicht.", "Meine Großmutter wurde in einer kleinen Stadt am Meer geboren.", "Das Gerät darf nicht nass werden und muss vor Hitze geschützt sein.", "Wir danken für Ihr Schreiben und beantworten gern Ihre Fragen."],
        "fr": ["La réunion commence à neuf heures et dure environ deux heures.", "Veuillez renvoyer le formulaire signé à notre bureau avant vendredi.", "Le magasin est fermé le dimanche et les jours fériés.", "Mélanger la farine et le beurre et cuire le gâteau quarante minutes.", "Le prix comprend la livraison et ne change pas jusqu'à la fin de l'année.", "Ma grand-mère est née dans une petite ville au bord de la mer.", "L'appareil ne doit pas être mouillé et doit être tenu loin de la chaleur.", "Nous vous remercions de votre lettre et répondons volontiers à vos questions."],
        "es": ["La reunión empieza a las nueve y dura unas dos horas.", "Por favor, devuelva el formulario firmado a nuestra oficina antes del viernes.", "La tienda está cerrada los domingos y festivos.", "Mezcle la harina con la mantequilla y hornee el pastel cuarenta minutos.", "El precio incluye el envío y no cambia hasta fin de año.", "Mi abuela nació en un pueblo pequeño junto al mar.", "El aparato no debe mojarse y hay que mantenerlo lejos del calor.", "Le agradecemos su carta y con gusto respondemos a sus preguntas."],
        "ja": ["会議は九時に始まり、約二時間かかります。", "署名した用紙を金曜日までに事務所へ返送してください。", "店は日曜日と祝日は休みです。", "小麦粉とバターを混ぜて、ケーキを四十分焼きます。", "価格には送料が含まれ、年末まで変わりません。", "祖母は海の近くの小さな町で生まれました。", "この機器はぬらさず、熱から離して保管してください。", "お手紙ありがとうございます。ご質問に喜んでお答えします。"]]
    static let asked: [String: [String]] = [
        "en": ["how do I open a bank account", "where did I put the recipe for apple pie", "what does the lease say about parking", "who won the match", "letter from the lawyer", "photos of the new car", "when is the concert", "best way to clean windows", "notes about the history class", "cheap train tickets", "my salary for this year", "list of guests", "why is the computer so slow", "instructions for the coffee machine", "how much did the roof cost"],
        "de": ["wie eröffne ich ein Konto", "wo ist das Rezept für Apfelkuchen", "was steht im Vertrag über den Parkplatz", "wer hat das Spiel gewonnen", "Brief vom Anwalt", "Bilder vom neuen Auto", "wann ist das Konzert", "Fenster richtig putzen", "Notizen zum Geschichtsunterricht", "günstige Fahrkarten", "mein Gehalt in diesem Jahr", "Liste der Gäste", "warum ist der Rechner so langsam", "Anleitung für die Kaffeemaschine", "was hat das Dach gekostet"],
        "fr": ["comment ouvrir un compte en banque", "où est la recette de la tarte aux pommes", "que dit le bail sur le parking", "qui a gagné le match", "lettre de l'avocat", "photos de la nouvelle voiture", "quand a lieu le concert", "bien nettoyer les vitres", "notes du cours d'histoire", "billets de train pas chers", "mon salaire de cette année", "liste des invités", "pourquoi l'ordinateur est si lent", "mode d'emploi de la machine à café", "combien a coûté le toit"],
        "es": ["cómo abrir una cuenta en el banco", "dónde está la receta de la tarta de manzana", "qué dice el contrato sobre el aparcamiento", "quién ganó el partido", "carta del abogado", "fotos del coche nuevo", "cuándo es el concierto", "limpiar bien las ventanas", "apuntes de la clase de historia", "billetes de tren baratos", "mi sueldo de este año", "lista de invitados", "por qué el ordenador va tan lento", "instrucciones de la cafetera", "cuánto costó el tejado"],
        "ja": ["銀行口座の開き方", "りんごのケーキの作り方", "駐車場についての契約", "試合に勝った人", "弁護士からの手紙", "新しい車の写真", "コンサートはいつ", "窓のきれいな掃除方法", "歴史の授業のノート", "安い電車の切符", "今年の給料", "招待客の一覧", "パソコンが遅い理由", "コーヒーメーカーの説明書", "屋根の値段"]]

    // MARK: Languages

    /// The language of each passage. Short ones say little about theirs, so they take that of the whole.
    static func languages(_ all: [String]) -> [String?] {
        let r = NLLanguageRecognizer()
        func one(_ s: String) -> (String, Double)? { r.reset(); r.processString(String(s.prefix(2_000))); return r.languageHypotheses(withMaximum: 1).first.map { ($0.key.rawValue, $0.value) } }
        guard let main = one(all.prefix(12).joined(separator: "\n").filter { !$0.isNumber }) else { return all.map { _ in nil } }
        return all.map { s in
            let letters = s.filter(\.isLetter).count
            guard letters >= 12 else { return nil }
            guard letters >= 60, let (l, p) = one(s), p > 0.8 else { return main.0 }
            return l
        }
    }
    /// Which of these a question may be written in, with how likely it is.
    static func guess(_ question: String, among all: [String: Int]) -> [(String, Double)] {
        let total = Double(all.values.reduce(0, +))
        guard total > 0 else { return [] }
        if all.count == 1 { return [(all.first!.key, 1)] }
        let r = NLLanguageRecognizer()
        r.languageHints = Dictionary(uniqueKeysWithValues: all.map { (NLLanguage(rawValue: $0.key), 0.02 + Double($0.value) / total) })
        r.languageConstraints = all.keys.map { NLLanguage(rawValue: $0) }
        r.processString(question)
        let h = r.languageHypotheses(withMaximum: 3).filter { $0.value >= 0.12 }.sorted { $0.value > $1.value }.map { ($0.key.rawValue, $0.value) }
        return h.isEmpty ? [(all.max { $0.value < $1.value }!.key, 1)] : h
    }
    private static func family(_ lang: String) -> String? {
        switch lang {
        case "ja", "ko", "zh-Hans", "zh-Hant": "ja"
        case "de", "fr", "es": lang
        default: nil
        }
    }
    private func model(_ lang: String) -> NLContextualEmbedding? {
        if let c = context[lang] { return c }
        guard let c = NLContextualEmbedding(language: NLLanguage(rawValue: lang)), c.hasAvailableAssets else { return nil }
        // One model stands for many languages
        if let same = context.values.first(where: { $0.modelIdentifier == c.modelIdentifier }) { context[lang] = same; return same }
        guard (try? c.load()) != nil else { return nil }
        context[lang] = c
        return c
    }
    private static let latin: Set<String> = ["de", "fr", "es", "it", "pt", "nl", "sv", "da", "nb", "fi", "pl", "cs", "tr", "vi", "id", "ro", "hu", "hr", "sk"]
    private static let dense: Set<String> = ["ja", "ko", "zh-Hans", "zh-Hant"]
    /// Languages with a model that is on this Mac. Nothing is loaded for this, and nothing is asked of macOS that would fetch one.
    var usable: [String] { Self.usable }
    var signature: String { Self.signature }
    static let usable: [String] = {
        var out = NLEmbedding.wordEmbedding(for: .english) != nil ? ["en"] : []
        for l in latin.union(dense).sorted() where NLContextualEmbedding(language: NLLanguage(rawValue: l))?.hasAvailableAssets == true { out.append(l) }
        return out
    }()
    /// Which models there are, to notice when macOS brings others.
    static let signature: String = {
        var ids = Set(["1", "en\(NLEmbedding.currentRevision(for: .english))"])
        for l in usable where l != "en" { if let c = NLContextualEmbedding(language: NLLanguage(rawValue: l)) { ids.insert("\(c.modelIdentifier).\(c.revision)") } }
        return ids.sorted().joined(separator: " ")
    }()
    func quality(_ lang: String) -> Quality { !usable.contains(lang) ? .none : lang == "en" ? .good : ["de", "fr", "es", "ja"].contains(lang) ? .fair : .unmeasured }

    // MARK: Vectors

    static func small(_ v: [Double]) -> [Int8] { let m = v.reduce(0) { max($0, abs($1)) }; return m > 0 ? v.map { Int8(($0 / m * 127).rounded()) } : v.map { _ in 0 } }
    private static func unit(_ v: [Double]) -> [Double] { let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot(); return n > 0 ? v.map { $0 / n } : v }
    private func vector(word: String) -> [Double]? {
        if let v = words[word] { return v }
        if words.count > 60_000 { words = [:] }
        let v = english?.vector(for: word).map(Self.unit)
        words[word] = v
        return v
    }
    private static func content(_ s: String) -> [String] {
        let all = Words.tokens(s).filter { $0.word.contains(where: \.isLetter) }.map { s[$0.range].lowercased() }, few = all.filter { !Words.common.contains(Words.fold($0)) }
        return few.isEmpty ? all : few
    }
    private func mean(_ s: String, _ lang: String) -> [Double]? {
        guard let m = model(lang), let r = try? m.embeddingResult(for: s, language: NLLanguage(rawValue: lang)) else { return nil }
        var sum = [Double](repeating: 0, count: m.dimension), n = 0.0
        r.enumerateTokenVectors(in: s.startIndex..<s.endIndex) { v, _ in for i in v.indices { sum[i] += v[i] }; n += 1; return true }
        return n > 0 ? sum.map { $0 / n } : nil
    }
    private func centre(_ lang: String) -> Centres.One? {
        if let c = centres[lang] { return c }
        // A language without sentences of its own takes those of the others in the same model
        let from = Self.family(lang).map { [$0] } ?? ["de", "es", "fr"]
        func middle(_ all: [String: [String]]) -> [Double]? {
            let v = from.flatMap { l in all[l]!.compactMap { mean($0, l) } }
            guard let f = v.first else { return nil }
            return v.reduce([Double](repeating: 0, count: f.count)) { a, b in zip(a, b).map(+) }.map { $0 / Double(v.count) }
        }
        guard let t = middle(Self.plain), let q = middle(Self.asked) else { return nil }
        let one = Centres.One(text: t, question: q)
        centres.set(lang, one)
        return one
    }
    /// The numbers of a passage; zeros when nothing in it has a meaning.
    func passage(_ text: String, title: String, lang: String) -> [Int8]? {
        turn.withLock { autoreleasepool {
            if lang == "en" {
                guard english != nil else { return nil }
                var sum = [Double](repeating: 0, count: 300)
                for w in Self.content(title + " " + text) { if let v = vector(word: w) { for i in v.indices { sum[i] += v[i] } } }
                return Self.small(sum)
            }
            guard let c = centre(lang), let m = mean(title + ". " + text, lang) else { return nil }
            return Self.small(zip(m, c.text).map(-))
        } }
    }
    /// The numbers of a question. `rarity` says how much a word tells.
    func question(_ text: String, lang: String, rarity: (String) -> Double) -> [Int8]? {
        turn.withLock {
            if lang == "en" {
                var sum = [Double](repeating: 0, count: 300)
                for w in Self.content(text) { if let v = vector(word: w) { let k = rarity(w); for i in v.indices { sum[i] += v[i] * k } } }
                return sum.contains { $0 != 0 } ? Self.small(sum) : nil
            }
            guard let c = centre(lang), let m = mean(text, lang) else { return nil }
            return Self.small(zip(m, c.question).map(-))
        }
    }
    /// The words of an English passage that come close to one of the question.
    func related(_ question: String, in text: String) -> [Range<String.Index>] {
        turn.withLock {
            let q = Self.content(question).compactMap(vector(word:))
            guard !q.isEmpty else { return [] }
            var near: [String: Bool] = [:]
            return Words.tokens(text).filter { t in
                guard !t.isPair, t.word.count > 2, !Words.common.contains(t.word) else { return false }
                if let n = near[t.word] { return n }
                let n = vector(word: text[t.range].lowercased()).map { v in q.contains { zip($0, v).reduce(0) { $0 + $1.0 * $1.1 } >= 0.52 } } ?? false
                near[t.word] = n
                return n
            }.map(\.range)
        }
    }
    /// Gives the memory of the big models back.
    func rest() { turn.withLock { context.values.forEach { $0.unload() }; context = [:]; words = [:] } }
}
