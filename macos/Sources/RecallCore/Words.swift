import Foundation

/// Takes texts apart into words, the same way for the index, the question and the marks.
public enum Words {
    struct Token { let range: Range<String.Index>; let word: String; let isPair: Bool }

    static func fold(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 < 128 }) { return s.lowercased() }
        return s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased().replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ı", with: "i").precomposedStringWithCanonicalMapping
    }
    private enum Script { case han, hiragana, katakana, hangul }
    private static func script(_ u: Unicode.Scalar) -> Script? {
        switch u.value {
        case 0x3041...0x309F: .hiragana
        case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: .katakana
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF, 0x3005, 0x3007: .han
        case 0xAC00...0xD7A3, 0x1100...0x11FF: .hangul
        default: nil
        }
    }
    /// Words between everything that is no letter or digit. Chinese, Japanese and Korean have no gaps: there every two signs make a word.
    static func tokens(_ s: String) -> [Token] {
        var out: [Token] = [], start: String.Index?, run: [String.Index] = [], isHiragana = false
        func endWord(_ i: String.Index) { if let a = start { let w = fold(String(s[a..<i])).filter { $0.isLetter || $0.isNumber }; if !w.isEmpty, w.utf8.count <= 200 { out.append(Token(range: a..<i, word: w, isPair: false)) }; start = nil } }
        func endRun(_ i: String.Index) {
            if run.count == 1 { out.append(Token(range: run[0]..<i, word: fold(String(s[run[0]..<i])), isPair: true)) }
            for n in 0..<max(0, run.count - 1) { let e = n + 2 < run.count ? run[n + 2] : i; out.append(Token(range: run[n]..<e, word: fold(String(s[run[n]..<e])), isPair: true)) }
            run = []
        }
        for i in s.indices {
            let c = s[i], u = c.unicodeScalars.first!
            if u.value >= 0x1100, let k = script(u) {
                endWord(i)
                // Japanese endings are written in hiragana: they part words like a gap
                if (k == .hiragana) != isHiragana { endRun(i) }
                isHiragana = k == .hiragana
                run.append(i)
            }
            else if c.isLetter || c.isNumber { endRun(i); if start == nil { start = i } }
            else { endWord(i); endRun(i) }
        }
        endWord(s.endIndex); endRun(s.endIndex)
        return out
    }
    static func index(_ s: String) -> String { tokens(s).map(\.word).joined(separator: " ") }

    // MARK: The question

    /// One thing that was asked for.
    public struct Term: Hashable, Sendable {
        /// Several for a phrase, else one.
        var words: [String]
        var isExact: Bool
        /// A single sign of Chinese or Japanese; it may begin a longer word.
        var isSign = false
        /// The word without its ending.
        var stem: String?
        func matches(_ w: String) -> Bool { w == words[0] || isSign && w.hasPrefix(words[0]) || !isExact && (words[0].count >= 4 && w.hasPrefix(words[0]) || stem.map { w.hasPrefix($0) && w.count <= $0.count + 6 } ?? false || Words.stem(w) == words[0]) }
    }
    static let common: Set<String> = Set("""
    the a an and or of to in is are was were be been it its i my me we you your he she his her they their them our us do does did what when where which who why how for on at with from by this that these those am have has had can could will would may must should not no there while some if so as but than then up out about also all any each very more most just get got
    der die das den dem des ein eine einen einem einer eines und oder zu im ist sind war waren sein es ich mein meine mich mir wir sie ihr ihre ihren ihrem ihnen er wann wo wer warum wie fur auf am mit von vom bei bis aus nach vor um dass wenn darf soll muss kann hat haben habe wird werden wurde nicht kein keine auch nur noch man sich
    le la les l un une et ou au aux en est sont etait etre il elle je mon ma mes nous vous votre vos ils ce cette ces que qui quoi quand pourquoi comment pour sur avec par dans ai ont avoir ne pas plus si se son sa ses qu
    el los las unos unas y o del al es son era ser lo yo mi mis su sus quien cuando donde porque como cual esta este ha han he hay muy tiene tengo puedo sobre con sin mas
    il lo gli i di da che chi non per una sono e nel nella della het een van dat niet met voor zijn is os as do da dos das um uma nao para com
    """.split { $0 == " " || $0 == "\n" }.map(String.init))
    private static let endings = ["ungen", "ation", "ing", "ern", "aux", "ies", "ed", "es", "en", "er", "em", "os", "as", "e", "s", "n", "a", "o", "y"]
    static func stem(_ w: String) -> String? {
        guard w.count >= 5, w.contains(where: \.isLetter) else { return nil }
        for e in endings where w.hasSuffix(e) && w.count - e.count >= 4 { return String(w.dropLast(e.count)) }
        return nil
    }
    /// What to look for. Words that stand in every text are left out, unless there are no others.
    public static func terms(_ question: String) -> [Term] {
        var out: [Term] = [], rest = question
        // "in quotation marks"
        let marks = CharacterSet(charactersIn: "\"“”„«»")
        let parts = question.components(separatedBy: marks)
        if parts.count >= 3 {
            rest = ""
            for (n, p) in parts.enumerated() {
                if n % 2 == 1, n < parts.count - 1 { let w = tokens(p).map(\.word); if !w.isEmpty { out.append(Term(words: Array(w.prefix(20)), isExact: true)) } } else { rest += " " + p }
            }
        }
        var plain: [Term] = [], dull: [Term] = []
        for t in tokens(rest).prefix(60) {
            if t.isPair {
                // Endings and small words of Japanese are written in hiragana
                let isDull = t.word.unicodeScalars.contains { script($0) == .hiragana }
                (isDull ? { dull.append($0) } : { plain.append($0) })(Term(words: [t.word], isExact: true, isSign: t.word.count == 1))
            } else {
                let x = Term(words: [t.word], isExact: false, stem: stem(t.word))
                if common.contains(t.word) || t.word.count == 1 && !t.word.first!.isNumber { dull.append(x) } else { plain.append(x) }
            }
        }
        var seen = Set<Term>()
        return (out + (plain.isEmpty && out.isEmpty ? dull : plain)).filter { seen.insert($0).inserted }.prefix(24).map { $0 }
    }
    /// The same for SQLite's full-text search. Only letters and digits get into it.
    static func match(_ t: Term) -> String {
        let p = "\"" + t.words.joined(separator: " ") + "\""
        if t.isSign { return p + "*" }
        if t.isExact { return p }
        var all = [p]
        if t.words[0].count >= 4 { all.append(p + "*") }
        if let s = t.stem { all.append("\"\(s)\"*") }
        return all.count == 1 ? p : "(" + all.joined(separator: " OR ") + ")"
    }

    /// Where the words of the question stand in a text.
    public static func marks(_ terms: [Term], in text: String) -> [Range<String.Index>] {
        guard !terms.isEmpty else { return [] }
        let all = tokens(text)
        var out: [Range<String.Index>] = []
        for t in terms {
            if t.words.count > 1 {
                guard all.count >= t.words.count else { continue }
                for n in 0...(all.count - t.words.count) where all[n..<n + t.words.count].elementsEqual(t.words, by: { $0.word == $1 }) { out.append(all[n].range.lowerBound..<all[n + t.words.count - 1].range.upperBound) }
            } else { for x in all where t.matches(x.word) { out.append(x.range) } }
        }
        return joined(out)
    }
    static func joined(_ r: [Range<String.Index>]) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for x in r.sorted(by: { $0.lowerBound < $1.lowerBound }) { if let l = out.last, x.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, x.upperBound) } else { out.append(x) } }
        return out
    }

    // MARK: Passages

    /// Cuts a page into passages of about 600 letters, between sentences where it can.
    static func passages(_ page: String) -> [String] {
        var out: [String] = [], now = "", count = 0
        let isDense = page.unicodeScalars.prefix(2_000).filter { script($0) != nil }.count * 3 > min(2_000, page.unicodeScalars.count)
        let good = isDense ? 250 : 600, most = good * 3 / 2
        func end() { let t = now.trimmingCharacters(in: .whitespacesAndNewlines); if t.contains(where: { $0.isLetter || $0.isNumber }) { out.append(t) }; now = ""; count = 0 }
        func add(_ s: String, _ n: Int) {
            if count > 0, count + n > good { end() }
            if n <= most { now += s; count += n; return }
            // A sentence without an end: cut between words
            var piece = "", k = 0
            for c in s { piece.append(c); k += 1; if k >= good && !c.isLetter && !c.isNumber || k >= most { now = piece; end(); piece = ""; k = 0 } }
            now = piece; count = k
        }
        var sentence = "", n = 0, space = false, last: Character = " "
        for c in page {
            if c.isNewline { if last != "\n" { if last != " " || !sentence.isEmpty { sentence.append("\n"); n += 1 }; add(sentence, n); sentence = ""; n = 0; last = "\n" }; space = false; continue }
            if c.isWhitespace || c == "\0" { space = true; continue }
            if space, last != "\n" {
                sentence.append(" "); n += 1
                if ".!?…:;".contains(last) { add(sentence, n); sentence = ""; n = 0 }
            }
            space = false
            sentence.append(c); n += 1; last = c
            if "。！？".contains(c) { add(sentence, n); sentence = ""; n = 0 }
        }
        add(sentence, n)
        end()
        return out
    }
    /// The name of a file as something to search.
    static func title(_ name: String) -> String { (name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: ".", with: " ") }
}
