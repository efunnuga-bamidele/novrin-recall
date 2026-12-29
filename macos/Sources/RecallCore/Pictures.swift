import AppKit
import ImageIO
import PDFKit
import Vision

/// Apple's text recognition said nothing at all, not even that there is no text.
struct NotReady: Error {}

/// Bare dots, four bytes each. The helper sends them like this, so that the app never takes apart a picture that a stranger's file had a hand in.
public struct Drawing: Equatable, Sendable {
    public let width: Int, height: Int
    let dots: Data
    static let most = 12_000_000

    init?(_ i: CGImage) {
        guard i.width > 0, i.height > 0, i.width * i.height <= Self.most else { return nil }
        var d = Data(count: i.width * i.height * 4)
        let isDone = d.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return true
        }
        guard isDone else { return nil }
        (width, height, dots) = (i.width, i.height, d)
    }
    /// Width and height, then the dots. Nil when they do not fit together.
    init?(wire: Data) {
        guard wire.count > 8 else { return nil }
        func number(_ at: Int) -> Int { wire.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
        let w = number(0), h = number(4)
        guard w > 0, h > 0, w <= Self.most, h <= Self.most, w * h <= Self.most, wire.count == 8 + w * h * 4 else { return nil }
        (width, height, dots) = (w, h, Data(wire.dropFirst(8)))
    }
    var wire: Data { var d = Data(); for n in [width, height] { for k in [24, 16, 8, 0] { d.append(UInt8(n >> k & 255)) } }; return d + dots }
    public var image: CGImage? {
        CGDataProvider(data: dots as CFData).flatMap { CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
}

enum Pictures {
    static func open(_ data: Data, side: Int = Limits.side, frame: Int = 0) throws -> CGImage {
        guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(s) > frame, let p = CGImageSourceCopyPropertiesAtIndex(s, frame, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { throw Trouble(Reason.damaged) }
        guard w <= Limits.pixels / h else { throw Trouble("The picture has more than 200 million pixels.") }
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, frame, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(side, max(w, h)), kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw Trouble(Reason.damaged) }
        return i
    }
    static func read(_ data: Data, _ sink: Extract.Sink) throws -> Extract.Note? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { throw Trouble(Reason.damaged) }
        // Only a TIFF has pages; the other kinds have moments or sizes
        let count = CGImageSourceGetType(s) as String? == "public.tiff" ? CGImageSourceGetCount(s) : 1
        for n in 0..<max(1, min(count, Limits.picturePages)) {
            try autoreleasepool { try sink.put(Page(number: count > 1 ? n + 1 : 0, text: text(open(data, frame: n)))) }
        }
        return count > Limits.picturePages ? "Only the first 150 pages were read." : nil
    }
    private static func lines(_ i: CGImage) throws -> [VNRecognizedText] {
        guard i.width >= 24, i.height >= 12 else { return [] }
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.automaticallyDetectsLanguage = true
        do { try VNImageRequestHandler(cgImage: i).perform([r]) } catch { throw NotReady() }
        return (r.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.3 }
    }
    static func text(_ i: CGImage) throws -> String { try lines(i).map(\.string).joined(separator: "\n") }

    /// An invented picture, to get the recognition ready without a file of the user.
    static func sample() -> CGImage { draw(NSSize(width: 900, height: 300)) { NSAttributedString(string: "Recall 2026\nHello, Grüße, bonjour", attributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]).draw(in: NSRect(x: 40, y: 40, width: 820, height: 220)) } }
    static func draw(_ size: NSSize, _ body: () -> Void) -> CGImage {
        let c = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(.white)
        c.fill(CGRect(origin: .zero, size: size))
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        body()
        NSGraphicsContext.current = old
        return c.makeImage()!
    }

    // MARK: Looking at a page

    private static func mark(_ c: CGContext, _ r: CGRect) {
        c.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1))
        c.setBlendMode(.multiply)
        c.addPath(CGPath(roundedRect: r.insetBy(dx: -2, dy: -1), cornerWidth: min(3, r.width / 2), cornerHeight: min(3, r.height / 2), transform: nil))
        c.fillPath()
        c.setBlendMode(.normal)
    }
    /// The page or picture with the words marked.
    static func show(_ data: Data, name: String, page: Int, terms: [Words.Term], width: Int) throws -> Drawing {
        let i: CGImage
        if Kind(name: name) == .pdf {
            guard let d = PDFDocument(data: data), !d.isLocked, let p = d.page(at: max(0, page - 1)) else { throw Trouble(Reason.damaged) }
            let box = p.bounds(for: .cropBox), turned = p.rotation % 180 != 0, w = turned ? box.height : box.width, h = turned ? box.width : box.height
            guard w > 1, h > 1, w.isFinite, h.isFinite else { throw Trouble(Reason.damaged) }
            let k = min(Double(width) / w, Double(width) * 3 / h, (Double(Drawing.most) / (w * h)).squareRoot() * 0.99)
            let marks = p.string.map { s in Words.marks(terms, in: s).flatMap { r in p.selection(for: NSRange(r, in: s))?.selectionsByLine().map { $0.bounds(for: p) } ?? [] } } ?? []
            i = draw(NSSize(width: w * k, height: h * k)) {
                let c = NSGraphicsContext.current!.cgContext
                c.scaleBy(x: k, y: k)
                p.draw(with: .cropBox, to: c)
                c.concatenate(p.transform(for: .cropBox))
                for r in marks { mark(c, r) }
            }
        } else {
            let photo = try open(data, side: width, frame: max(0, page - 1)), size = NSSize(width: photo.width, height: photo.height)
            let found = terms.isEmpty ? [] : (try? lines(photo)) ?? []
            i = draw(size) {
                let c = NSGraphicsContext.current!.cgContext
                c.draw(photo, in: CGRect(origin: .zero, size: size))
                for l in found { for r in Words.marks(terms, in: l.string) { if let b = try? l.boundingBox(for: r)?.boundingBox { mark(c, VNImageRectForNormalizedRect(b, photo.width, photo.height)) } } }
            }
        }
        guard let out = Drawing(i) else { throw Trouble(Reason.damaged) }
        return out
    }
}

enum PDFText {
    static func read(_ data: Data, _ sink: Extract.Sink) throws -> Extract.Note? {
        guard let d = PDFDocument(data: data) else { throw Trouble(Reason.damaged) }
        if d.isLocked { throw Trouble(Reason.locked) }
        var pictures = 0, isShort = false
        for n in 0..<min(d.pageCount, Limits.pages) {
            if sink.isFull { break }
            try autoreleasepool {
                guard let p = d.page(at: n) else { return }
                var t = p.string ?? ""
                // A scanned page has no text, or only a stamp
                if t.filter({ $0.isLetter || $0.isNumber }).count < 12 {
                    if pictures < Limits.picturePages { pictures += 1; let seen = try Pictures.text(render(p)); if seen.count > t.count { t = seen } } else { isShort = true }
                }
                for a in p.annotations {
                    if a.type == "Widget" { if a.widgetFieldType == .text, !a.isPasswordField, let s = a.widgetStringValue { t += "\n" + s } } else if let s = a.contents, !t.contains(s) { t += "\n" + s }
                }
                try sink.put(Page(number: n + 1, text: t))
            }
        }
        return d.pageCount > Limits.pages ? "Only the first 3,000 pages were read." : isShort ? "Only the first 150 scanned pages were read." : nil
    }
    private static func render(_ p: PDFPage) -> CGImage {
        let box = p.bounds(for: .cropBox), turned = p.rotation % 180 != 0, w = turned ? box.height : box.width, h = turned ? box.width : box.height
        guard w > 1, h > 1, w.isFinite, h.isFinite else { return Pictures.draw(NSSize(width: 1, height: 1)) {} }
        // 200 dots per inch, as a scanner does it
        let k = min(200.0 / 72, 3_000 / max(w, h))
        return Pictures.draw(NSSize(width: w * k, height: h * k)) { let c = NSGraphicsContext.current!.cgContext; c.scaleBy(x: k, y: k); p.draw(with: .cropBox, to: c) }
    }
}
