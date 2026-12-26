// Read image draws, not image pixels. Invoked by audit-overlap.py on an admitted PDF.
import CoreGraphics
import Darwin
import Foundation

private func valid(_ r: CGRect) -> Bool {
    !r.isNull && [r.minX, r.minY, r.maxX, r.maxY, r.width, r.height, r.width * r.height]
        .allSatisfy(\.isFinite) && r.width > 0 && r.height > 0 && r.width * r.height > 0
}

private func box(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.maxX, r.maxY] }

private func numbers(_ array: CGPDFArrayRef?, _ count: Int) -> [CGFloat]? {
    guard let array, CGPDFArrayGetCount(array) == count else { return nil }
    var result = [CGFloat]()
    for i in 0..<count {
        var number: CGPDFReal = 0
        guard CGPDFArrayGetNumber(array, i, &number), number.isFinite else { return nil }
        result.append(number)
    }
    return result
}

private func matrix(_ v: [CGFloat]) -> CGAffineTransform {
    CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
}

private func pageResources(_ page: CGPDFPage) -> CGPDFDictionaryRef? {
    var node = page.dictionary
    for _ in 0..<64 {
        guard let dict = node else { break }
        var resources: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(dict, "Resources", &resources) { return resources }
        node = nil
        CGPDFDictionaryGetDictionary(dict, "Parent", &node)
    }
    return nil
}

private struct Placement: Encodable {
    let draw: Int
    let object: Int
    let resource_path: [String]
    let pixels: [Int]
    let quad: [[CGFloat]]
    let bbox: [CGFloat]
    let bounded_bbox: [CGFloat]?
}

private struct Page: Encodable {
    let page: Int
    var size: [CGFloat]? = nil
    var images: [Placement] = []
    var stencils = 0
    var errors: [String] = []
}

private final class Audit {
    struct State {
        var transform: CGAffineTransform
        var clip: CGRect
    }

    var page: Page
    var objects: [CGPDFStreamRef: Int] = [:]
    let operators = CGPDFOperatorTableCreate()!

    init(_ number: Int) {
        page = Page(page: number)
        CGPDFOperatorTableSetCallback(operators, "q") { _, info in
            let frame = Frame.get(info)
            frame.stack.append(frame.state)
        }
        CGPDFOperatorTableSetCallback(operators, "Q") { _, info in
            let frame = Frame.get(info)
            if let state = frame.stack.popLast() { frame.state = state }
            else { frame.audit.error("unbalanced graphics-state restore") }
        }
        CGPDFOperatorTableSetCallback(operators, "cm") { scanner, info in
            let frame = Frame.get(info)
            var v = [CGFloat](repeating: 0, count: 6)
            for i in v.indices.reversed() {
                guard CGPDFScannerPopNumber(scanner, &v[i]), v[i].isFinite else {
                    frame.audit.error("invalid image or graphics transform")
                    return
                }
            }
            frame.state.transform = matrix(v).concatenating(frame.state.transform)
        }
        CGPDFOperatorTableSetCallback(operators, "Do") { scanner, info in
            Frame.get(info).draw(scanner)
        }
        CGPDFOperatorTableSetCallback(operators, "BI") { _, info in
            Frame.get(info).audit.error("inline image geometry is unsupported")
        }
        CGPDFOperatorTableSetCallback(operators, "BDC") { scanner, info in
            var properties: CGPDFObjectRef?
            var tag: UnsafePointer<CChar>?
            if CGPDFScannerPopObject(scanner, &properties), CGPDFScannerPopName(scanner, &tag),
               let tag, String(cString: tag) == "OC" {
                Frame.get(info).audit.error("optional-content visibility is not evaluated")
            }
        }
    }

    deinit { CGPDFOperatorTableRelease(operators) }

    func error(_ message: String) {
        if !page.errors.contains(message) { page.errors.append(message) }
    }

    func inspect(_ pdfPage: CGPDFPage) -> Page {
        let crop = pdfPage.getBoxRect(.cropBox).intersection(pdfPage.getBoxRect(.mediaBox))
        guard valid(crop), pdfPage.rotationAngle % 90 == 0 else {
            error("invalid page box or rotation")
            return page
        }
        let sideways = pdfPage.rotationAngle % 180 != 0
        let bounds = CGRect(x: 0, y: 0, width: sideways ? crop.height : crop.width,
                            height: sideways ? crop.width : crop.height)
        page.size = [bounds.width, bounds.height]
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height)
        let transform = pdfPage.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true)
        let content = CGPDFContentStreamCreateWithPage(pdfPage)
        defer { CGPDFContentStreamRelease(content) }
        let state = State(transform: transform.concatenating(flip), clip: bounds)
        Frame(audit: self, state: state, resources: pageResources(pdfPage)).scan(content)
        return page
    }
}

private final class Frame {
    let audit: Audit
    var state: Audit.State
    var stack: [Audit.State] = []
    let resources: CGPDFDictionaryRef?
    let path: [String]
    let forms: [CGPDFStreamRef]

    init(audit: Audit, state: Audit.State, resources: CGPDFDictionaryRef?,
         path: [String] = [], forms: [CGPDFStreamRef] = []) {
        self.audit = audit
        self.state = state
        self.resources = resources
        self.path = path
        self.forms = forms
    }

    static func get(_ info: UnsafeMutableRawPointer?) -> Frame {
        Unmanaged<Frame>.fromOpaque(info!).takeUnretainedValue()
    }

    func scan(_ content: CGPDFContentStreamRef) {
        let scanner = CGPDFScannerCreate(content, audit.operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        let success = withExtendedLifetime(self) { CGPDFScannerScan(scanner) }
        if !success { audit.error("content stream scan failed") }
        // A final unpopped q is harmless to the placements; each stream frame starts fresh.
    }

    func draw(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        var stream: CGPDFStreamRef?
        var subtype: UnsafePointer<CChar>?
        let content = CGPDFScannerGetContentStream(scanner)
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(content, "XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dict = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype else {
            audit.error("missing or malformed XObject draw")
            return
        }
        let resource = path + [String(cString: name)]
        var optionalContent: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "OC", &optionalContent) {
            audit.error("optional-content visibility is not evaluated")
        }
        switch String(cString: subtype) {
        case "Image": image(stream, dict, resource)
        case "Form": form(stream, dict, resource, content)
        default: audit.error("unsupported XObject subtype")
        }
    }

    private func image(_ stream: CGPDFStreamRef, _ dict: CGPDFDictionaryRef, _ resource: [String]) {
        var stencil: CGPDFBoolean = 0
        if CGPDFDictionaryGetBoolean(dict, "ImageMask", &stencil), stencil != 0 {
            audit.page.stencils += 1
            return
        }
        var w: CGPDFInteger = 0, h: CGPDFInteger = 0
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let t = state.transform
        let rect = unit.applying(t)
        let determinant = t.a * t.d - t.b * t.c
        guard CGPDFDictionaryGetInteger(dict, "Width", &w), w > 0,
              CGPDFDictionaryGetInteger(dict, "Height", &h), h > 0,
              valid(rect), determinant.isFinite, determinant != 0 else {
            audit.error("image has missing pixels or invalid geometry")
            return
        }
        let object = audit.objects[stream, default: audit.objects.count + 1]
        audit.objects[stream] = object
        let quad = [(0.0, 0.0), (1, 0), (1, 1), (0, 1)].map { x, y in
            let p = CGPoint(x: x, y: y).applying(t)
            return [p.x, p.y]
        }
        let bounded = rect.intersection(state.clip)
        audit.page.images.append(Placement(draw: audit.page.images.count + 1, object: object,
                                           resource_path: resource, pixels: [w, h], quad: quad,
                                           bbox: box(rect), bounded_bbox: valid(bounded) ? box(bounded) : nil))
    }

    private func form(_ stream: CGPDFStreamRef, _ dict: CGPDFDictionaryRef, _ resource: [String],
                      _ parent: CGPDFContentStreamRef) {
        guard forms.count < 64, !forms.contains(stream) else {
            audit.error("recursive or excessively nested Form XObject")
            return
        }
        var state = self.state
        var array: CGPDFArrayRef?
        var entry: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "Matrix", &entry) {
            guard CGPDFDictionaryGetArray(dict, "Matrix", &array), let v = numbers(array, 6) else {
                audit.error("invalid Form XObject matrix")
                return
            }
            state.transform = matrix(v).concatenating(state.transform)
        }
        guard CGPDFDictionaryGetArray(dict, "BBox", &array), let v = numbers(array, 4) else {
            audit.error("missing or invalid Form XObject BBox")
            return
        }
        let bounds = CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]).applying(state.transform)
        guard valid(bounds) else {
            audit.error("invalid transformed Form XObject BBox")
            return
        }
        state.clip = state.clip.intersection(bounds)
        var own: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(dict, "Resources", &own)
        guard let effective = own ?? resources else {
            audit.error("missing Form XObject resources")
            return
        }
        let content = CGPDFContentStreamCreateWithStream(stream, effective, parent)
        defer { CGPDFContentStreamRelease(content) }
        Frame(audit: audit, state: state, resources: effective, path: resource, forms: forms + [stream]).scan(content)
    }
}

private func inputDocument() -> CGPDFDocument? {
    // stdin is an inherited, admitted regular-file descriptor, not a pipe or a path to reopen.
    var info = stat()
    guard fstat(STDIN_FILENO, &info) == 0, info.st_size > 0,
          info.st_mode & S_IFMT == S_IFREG else { return nil }
    var callbacks = CGDataProviderDirectCallbacks(
        version: 0, getBytePointer: nil, releaseBytePointer: nil,
        getBytesAtPosition: { _, buffer, offset, count in
            var read: Int
            repeat { read = pread(STDIN_FILENO, buffer, count, offset) } while read < 0 && errno == EINTR
            return max(0, read)
        }, releaseInfo: nil)
    guard let provider = CGDataProvider(directInfo: nil, size: info.st_size, callbacks: &callbacks) else { return nil }
    return CGPDFDocument(provider)
}

private func main() throws {
    guard CommandLine.arguments.count == 1, let doc = inputDocument(),
          !doc.isEncrypted, doc.numberOfPages > 0 else {
        FileHandle.standardError.write(Data("could not open a non-encrypted PDF with pages\n".utf8))
        exit(1)
    }
    let pages = (1...doc.numberOfPages).map { number in
        if let page = doc.page(at: number) { return Audit(number).inspect(page) }
        return Page(page: number, errors: ["could not read page"])
    }
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(pages))
}

try main()
