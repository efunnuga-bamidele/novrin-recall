import Foundation
import Testing
@testable import RecallCore

/// What comes out of each kind of file.
@Suite(.serialized) struct ReadingTests {
    @Test func texts() throws {
        #expect(try extract(Data("Grüße\r\nzwei".utf8), "a.txt").text == "Grüße\r\nzwei")
        #expect(try extract("Grüße".data(using: .windowsCP1252)!, "a.txt").text == "Grüße")
        #expect(try extract("Grüße".data(using: .utf16)!, "a.md").text == "Grüße")
        #expect(fault { _ = try extract(Data([1, 0, 2, 0, 0, 3]), "a.txt") }?.contains("not a text") == true)
        #expect(fault { _ = try extract(Data(), "a.txt") } == "The file is empty.")
    }
    @Test func webPages() throws {
        let h = "<html><head><title>My &amp; page</title><style>p{color:red}</style><script>var secret='<p>no</p>'</script></head><body><!-- hidden --><p title=\"a>b\">Caf&eacute; &#228;&#x20AC;</p><div>one</div>two 3 < 4<img src='http://example.com/x.png'></body></html>"
        let t = try extract(Data(h.utf8), "a.html").text
        for w in ["My & page", "Café ä€", "one", "two 3 < 4"] { #expect(t.contains(w)) }
        for w in ["color", "secret", "hidden", "example", "a>b"] { #expect(!t.contains(w)) }
        #expect(try extract("<meta charset=\"iso-8859-1\"><p>Müll</p>".data(using: .isoLatin1)!, "a.htm").text.contains("Müll"))
        let a = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": ["WebResourceData": Data("<p>archived ü</p>".utf8), "WebResourceTextEncodingName": "UTF-8"]], format: .binary, options: 0)
        #expect(try extract(a, "a.webarchive").text.contains("archived ü"))
        #expect(try extract(Data("<p title=\"open>still here</p>".utf8), "a.html").text.contains("still here"))
        _ = try extract(Data("<<<!--<!-<a &#xFFFFFFFF; &#; </".utf8), "a.html")
    }
    @Test func richTexts() throws {
        #expect(try extract(Samples.rtf("Rich Grüße"), "a.rtf").text.contains("Rich Grüße"))
        #expect(try extract(Samples.doc("Old Word file"), "a.doc").text.contains("Old Word file"))
        #expect(fault { _ = try extract(Data("nonsense".utf8), "a.doc") } == Reason.damaged)
        #expect(fault { _ = try extract(Data("nonsense".utf8), "a.rtf") } == Reason.damaged)
    }
    @Test func word() throws {
        let more = "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>left</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>right</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:del><w:r><w:delText>gone</w:delText></w:r></w:del><w:r><w:instrText>PAGE</w:instrText></w:r></w:p>"
        let t = try extract(Samples.docx(["First & best", "Second"], note: "A footnote", extra: more), "a.docx").text
        #expect(t.contains("First & best\nSecond\n") && t.contains("left · right") && t.contains("A footnote"))
        #expect(!t.contains("gone") && !t.contains("PAGE"))
    }
    @Test func excel() throws {
        let (t, p, _) = try extract(Samples.xlsx([("Costs", [["Rent", "780.5", "date:46023"], ["Water & light", "61"]]), ("Empty", [])]), "a.xlsx")
        #expect(p.map(\.label) == ["Costs", "Empty"] && p.map(\.number) == [1, 2])
        #expect(t.contains("Rent · 780.5 · 2026-01-01\nWater & light · 61"))
    }
    @Test func powerPoint() throws {
        let p = try extract(Samples.pptx([(["Welcome", "to us"], nil), (["Numbers"], "Say this slowly")]), "a.pptx").pages
        #expect(p.map(\.number) == [1, 2] && p[0].text.hasPrefix("Welcome\nto us") && p[1].text.contains("Say this slowly") && !p[1].text.contains("77"))
    }
    @Test func pdf() throws {
        let p = try extract(Samples.pdf(["The first page has words", "The second page too"]), "a.pdf").pages
        #expect(p.map(\.number) == [1, 2] && p[1].text.contains("second page"))
        #expect(fault { _ = try extract(Samples.pdf(["Closed"], password: "x"), "a.pdf") } == Reason.locked)
        #expect(fault { _ = try extract(Data("%PDF-1.7 broken".utf8), "a.pdf") } == Reason.damaged)
    }

    // MARK: Files that mean harm

    @Test func outsideEntitiesAndTypes() throws {
        for evil in ["<!DOCTYPE a [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><w:document><w:t>&x;</w:t></w:document>", "<!DOCTYPE a [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;\">]><a>&b;</a>"] {
            let z = try ZipWriter.write([(name: "word/document.xml", data: Data(evil.utf8))])
            #expect(fault { _ = try extract(z, "a.docx") }?.contains("document type") == true)
        }
    }
    @Test func bombs() throws {
        // 500 MB of nothing in half a megabyte
        let z = try ZipWriter.write([(name: "word/document.xml", data: Data(count: 420_000_000))])
        #expect(z.count < 1_000_000)
        #expect(fault { _ = try extract(z, "a.docx") }?.contains("400 MB") == true)
        let deep = String(repeating: "<a>", count: 100_000)
        #expect(fault { _ = try extract(ZipWriter.write([(name: "word/document.xml", data: Data(deep.utf8))]), "a.docx") } == Reason.damaged)
        let many = try extract(Data(String(repeating: "word ", count: 500_000).utf8), "a.txt")
        #expect(many.text.count == Limits.letters && many.note != nil)
    }
    @Test func damagedOfficeFiles() throws {
        let good = Samples.docx(["Something to read"])
        for n in stride(from: 0, to: good.count, by: 7) { _ = fault { _ = try extract(good.prefix(n), "a.docx") } }
        for n in stride(from: 0, to: good.count, by: 5) { var d = good; d[n] ^= 0x5A; _ = fault { _ = try extract(d, "a.docx") } }
        #expect(fault { _ = try extract(Data([0xD0, 0xCF, 0x11, 0xE0]) + Data(count: 600), "a.docx") } == Reason.locked)
        #expect(fault { _ = try extract(ZipWriter.write([]), "a.xlsx") } != nil)
    }
    @Test func hugePicture() throws {
        // A small file that says it is 100,000 pixels wide and high
        var png = Samples.picture("x", width: 64, height: 64)
        png.replaceSubrange(16..<24, with: [0, 1, 0x86, 0xA0, 0, 1, 0x86, 0xA0])
        #expect(fault { _ = try extract(png, "a.png") } != nil)
        #expect(fault { _ = try extract(Data("no picture".utf8), "a.jpg") } == Reason.damaged)
    }
}

/// The helper in its lock.
@Suite(.serialized) struct HelperTests {
    @Test func readsThroughThePipe() throws {
        let h = ReaderHost(program: program, quality: .userInitiated)
        let (p, note) = try h.read(Samples.pdf(["Hello from the helper", "Page two has words as well"]), name: "a.pdf")
        #expect(p.count == 2 && p[0].text.contains("Hello from the helper") && note == nil)
        #expect(fault { _ = try h.read(Data("x".utf8), name: "a.pdf") } == Reason.damaged)
        // A bad file is an answer, not a fall: the same helper goes on
        #expect(try h.read(Data("one".utf8), name: "a.txt").pages.first?.text == "one")
        #expect(h.starts == 1)
        let big = Data(String(repeating: "Many words. ", count: 1_500_000).utf8)
        #expect(try h.read(big, name: "a.txt").note != nil)
    }
    @Test func marksWordsOnAPage() throws {
        let h = ReaderHost(program: program, quality: .userInitiated), d = Samples.pdf(["Heading\nThe rent is due in March"])
        let with = try h.show(d, name: "a.pdf", page: 1, question: "rent", width: 600), without = try h.show(d, name: "a.pdf", page: 1, question: "zebra", width: 600)
        #expect((with.width == 600 && with.image != nil) && with != without)
    }
    @Test func hangsAndFallsAreEnded() throws {
        var p = ReaderHost.Patience()
        (p.quiet, p.whole) = (1, 2)
        // A program that takes the order and says nothing, and one that ends at once
        let s = Sandbox()
        func script(_ name: String, _ body: String) -> URL { let u = s.write(name, "#!/bin/sh\n\(body)\n"); chmod(u.path, 0o755); return u }
        let slow = ReaderHost(program: URL(fileURLWithPath: "/bin/cat"), patience: p)
        #expect(throws: (any Error).self) { try slow.read(Data("x".utf8), name: "a.txt") }
        // It ends by itself, also on a busy Mac that takes seconds to start it
        let gone = ReaderHost(program: URL(fileURLWithPath: "/usr/bin/true"))
        #expect(throws: ReaderHost.Fall.crashed) { try gone.read(Data(count: 1 << 20), name: "a.txt") }
        let mute = ReaderHost(program: URL(fileURLWithPath: "/usr/bin/yes"), patience: p)
        #expect(throws: (any Error).self) { try mute.read(Data("x".utf8), name: "a.txt") }
        // The real one, with too little time and too little memory
        (p.quiet, p.whole) = (0, 0)
        let hasty = ReaderHost(program: program, patience: p)
        #expect(throws: ReaderHost.Fall.slow) { try hasty.read(Samples.pdf(["a"]), name: "a.pdf") }
        p = .init(); p.memory = 1 << 20
        #expect(throws: ReaderHost.Fall.memory) { try ReaderHost(program: program, patience: p).read(Samples.pdf(["a"]), name: "a.pdf") }
        _ = script
    }
    /// What the helper sends as a picture is only taken when width, height and length fit together.
    @Test func picturesFromTheHelperAreChecked() {
        func wire(_ w: UInt32, _ h: UInt32, _ dots: Int) -> Data { var d = Data(); for n in [w, h] { withUnsafeBytes(of: n.bigEndian) { d.append(contentsOf: $0) } }; return d + Data(count: dots) }
        #expect(Drawing(wire: wire(3, 2, 24))?.image?.width == 3)
        for bad in [wire(3, 2, 23), wire(3, 2, 25), wire(0, 2, 0), wire(.max, .max, 4), wire(0x4000_0000, 4, 0), Data(), Data(count: 7)] { #expect(Drawing(wire: bad) == nil) }
    }
    /// macOS starts a freshly downloaded app from a temporary folder, which has two names.
    @Test func readsWhenTheAppLiesInATemporaryFolder() throws {
        let place = URL(fileURLWithPath: "/tmp/novrin-recall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        let mac = place.appendingPathComponent("Some App.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        let copy = mac.appendingPathComponent("NovrinRecall")
        try FileManager.default.copyItem(at: program, to: copy)
        #expect(try ReaderHost(program: copy).read(Data("The heron".utf8), name: "a.txt").pages.first?.text == "The heron")
    }
    /// Getting ready takes a minute or two the first time on a Mac.
    @Test func readsPicturesAndScans() throws {
        let h = ReaderHost(program: program, quality: .userInitiated)
        do { _ = try h.read(Samples.picture("Invoice of the plumber"), name: "a.png") } catch is NotReady { try h.prepare() }
        #expect(try h.read(Samples.picture("Invoice of the plumber\nDie Rechnung für Öl"), name: "a.png").pages.first?.text == "Invoice of the plumber\nDie Rechnung für Öl")
        #expect(try h.read(Samples.picture("A photograph", type: .jpeg), name: "a.jpg").pages.first?.text == "A photograph")
        #expect(try h.read(Samples.pdf(["Scanned letter\nabout the garden fence"], scanned: true), name: "a.pdf").pages.first?.text.contains("garden fence") == true)
        #expect(try h.show(Samples.picture("Invoice of the plumber"), name: "a.png", page: 0, question: "plumber", width: 800) != h.show(Samples.picture("Invoice of the plumber"), name: "a.png", page: 0, question: "", width: 800))
        #expect(try h.read(Samples.picture("", width: 10, height: 10), name: "a.png").pages.first?.text == "")
    }
    /// The same lock around small tools of macOS that try what a taken-over helper would try.
    @Test func theLockHolds() throws {
        let s = Sandbox(), secret = s.write("a.txt", "TOPSECRET")
        func run(_ tool: String, _ arguments: [String], mayPrepare: Bool = false, caches: [String] = ["/nowhere"]) throws -> (Int32, String) {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: ReaderHost.sandbox)
            p.arguments = ["-p", ReaderHost.rules(program: tool, caches: caches, mayPrepare: mayPrepare), tool] + arguments
            p.standardOutput = o; p.standardError = FileHandle.nullDevice
            try p.run()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self))
        }
        #expect(try run("/bin/echo", ["hi"]) == (0, "hi\n"))
        #expect(try !run("/bin/cat", [secret.path]).1.contains("TOPSECRET"))
        #expect(try run("/bin/ls", [NSHomeDirectory()]).1.isEmpty)
        for mayPrepare in [false, true] {
            let new = s.docs.appendingPathComponent("new").path
            #expect(try run("/usr/bin/touch", [new], mayPrepare: mayPrepare).0 != 0 && !FileManager.default.fileExists(atPath: new))
        }
        #expect(try run("/usr/bin/nc", ["-z", "-w", "2", "127.0.0.1", "22"]).0 != 0)
        #expect(try run("/usr/bin/env", ["/bin/echo", "started"]).1.isEmpty)
        // Neither the settings nor the keychain of the user, nor settings of the Mac
        let domain = "org.novrin.recall.test-\(UUID().uuidString)"
        _ = try run("/usr/bin/defaults", ["write", domain, "a", "b"])
        #expect(UserDefaults(suiteName: domain)?.string(forKey: "a") == nil)
        #expect(try run("/usr/bin/defaults", ["read", "-g"]).1.isEmpty)
        #expect(try run("/usr/bin/security", ["list-keychains"]).1.isEmpty)
        #expect(try run("/bin/cat", ["/etc/hosts"]).1.isEmpty)
    }
}
