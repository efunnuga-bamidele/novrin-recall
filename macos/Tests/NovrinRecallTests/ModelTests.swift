import Foundation
import Testing
@testable import NovrinRecall
@testable import RecallCore

struct SnippetTests {
    @Test func staysAroundTheFirstMark() {
        let text = String(repeating: "Some words before it. ", count: 40) + "Here is the heron. " + String(repeating: "And more after it. ", count: 40)
        let at = text.distance(from: text.startIndex, to: text.range(of: "heron")!.lowerBound), s = Snippet(text, marks: [at..<at + 5], related: [], most: 200)
        #expect(s.text.hasPrefix("… ") && s.text.hasSuffix(" …") && s.text.count <= 204)
        #expect(Array(s.text)[s.marks[0]] == Array("heron")[...])
    }
    @Test func leavesShortTextsAlone() {
        let s = Snippet("Line one\nand 👩‍👩‍👧 two", marks: [0..<4], related: [13..<14])
        #expect(s.text == "Line one and 👩‍👩‍👧 two" && s.marks == [0..<4] && s.related == [13..<14])
        #expect(Snippet("", marks: [], related: []).text.isEmpty)
        // Marks beyond the end never reach outside
        #expect(marked("ab", [0..<9], [], .dark).characters.count == 2)
    }
}
@MainActor struct ModelTests {
    @Test func theDaysOfTheFilter() {
        let m = RecallModel(engine: Engine(place: URL(fileURLWithPath: "/nowhere"), program: URL(fileURLWithPath: "/nowhere"))), c = Calendar.current
        #expect(m.filter.isEmpty)
        m.span = .between
        (m.from, m.to) = (c.date(from: DateComponents(year: 2026, month: 5, day: 9, hour: 15))!, c.date(from: DateComponents(year: 2026, month: 5, day: 2, hour: 9))!)
        // Whole days, in whichever order they were picked
        #expect(m.filter.since == c.date(from: DateComponents(year: 2026, month: 5, day: 2)) && m.filter.until == c.date(from: DateComponents(year: 2026, month: 5, day: 10)))
        m.clearFilter()
        #expect(m.filter.isEmpty)
    }
}
