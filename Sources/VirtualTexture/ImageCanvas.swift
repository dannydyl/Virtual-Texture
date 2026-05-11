import AppKit

@MainActor
protocol ImageCanvasDelegate: AnyObject {
    func canvasLoadedImage(name: String, width: Int, height: Int)
}

@MainActor
final class ImageCanvas: NSView {
    private(set) var sourceImage: NSImage?
    private(set) var edgeMap: EdgeMap?
    private var edgeOverlay: CGImage?
    private(set) var imageName: String = ""

    var pointerNorm: NSPoint = NSPoint(x: -1, y: -1)   // (-1, -1) = no pointer
    var showEdgeOverlay: Bool = false
    var edgeThreshold: Int = 200 {
        didSet { rebuildEdgesFromGray() }
    }

    weak var canvasDelegate: ImageCanvasDelegate?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()

        guard let img = sourceImage else {
            drawPlaceholder()
            return
        }

        let rect = imageDisplayRect()
        img.draw(in: rect)

        if showEdgeOverlay, let cg = edgeOverlay {
            // Wrap as NSImage so AppKit handles the y-flip the same way it does for sourceImage.
            let overlay = NSImage(cgImage: cg, size: rect.size)
            overlay.draw(in: rect)
        }

        drawPointer(in: rect)
    }

    private func drawPlaceholder() {
        let str = NSAttributedString(
            string: "Drag an image here\n(bark, rock, cracked surface, anything textured)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 16),
                .foregroundColor: NSColor.lightGray,
                .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }(),
            ]
        )
        let size = str.size()
        str.draw(in: NSRect(
            x: bounds.midX - size.width/2,
            y: bounds.midY - size.height/2,
            width: size.width, height: size.height
        ))
    }

    private func drawPointer(in rect: NSRect) {
        guard pointerNorm.x >= 0, pointerNorm.y >= 0,
              pointerNorm.x <= 1, pointerNorm.y <= 1 else { return }
        let pt = NSPoint(
            x: rect.minX + pointerNorm.x * rect.width,
            y: rect.minY + pointerNorm.y * rect.height
        )
        let r: CGFloat = 14
        let circle = NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: r*2, height: r*2))
        NSColor.systemBlue.withAlphaComponent(0.30).setFill()
        circle.fill()
        NSColor.systemBlue.setStroke()
        circle.lineWidth = 2
        circle.stroke()
    }

    func imageDisplayRect() -> NSRect {
        guard let img = sourceImage else { return .zero }
        let imageSize = img.size
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return NSRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }

    /// Convert a normalized trackpad position (lower-left origin, y up) into image
    /// pixel coordinates (row 0 = top of image data).
    func imagePixelCoordinates(forTrackpadNorm norm: NSPoint) -> (px: Int, py: Int)? {
        guard let em = edgeMap else { return nil }
        guard norm.x >= 0, norm.x <= 1, norm.y >= 0, norm.y <= 1 else { return nil }
        let px = Int(CGFloat(em.width)  * norm.x)
        let py = Int(CGFloat(em.height) * (1 - norm.y))   // y flip
        return (min(em.width - 1, max(0, px)),
                min(em.height - 1, max(0, py)))
    }

    func sampleEdge(at norm: NSPoint) -> Bool {
        guard let em = edgeMap, let p = imagePixelCoordinates(forTrackpadNorm: norm) else { return false }
        return em.sample(x: p.px, y: p.py)
    }

    func sampleGradient(at norm: NSPoint) -> (gx: Int, gy: Int)? {
        guard let em = edgeMap, let p = imagePixelCoordinates(forTrackpadNorm: norm) else { return nil }
        return em.sampleGradient(x: p.px, y: p.py)
    }

    func sampleMagnitude(at norm: NSPoint) -> Int {
        guard let em = edgeMap, let p = imagePixelCoordinates(forTrackpadNorm: norm) else { return 0 }
        return em.sampleMagnitude(x: p.px, y: p.py)
    }

    // MARK: - Loading

    func loadImage(from url: URL) {
        guard let cg = decodeImage(at: url) else { return }
        // Display the full-resolution image, but run edge detection on a downscaled
        // copy so loads stay snappy on multi-megapixel PNGs.
        let workCG = downscaleCGImage(cg, maxWidth: 1600)
        guard let gs = loadGrayscale(from: workCG) else { return }
        let result = computeEdges(gray: gs.gray, width: gs.width, height: gs.height, threshold: edgeThreshold)
        sourceImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        imageName = url.lastPathComponent
        edgeMap = EdgeMap(width: gs.width, height: gs.height,
                          edges: result.edges, gx: result.gx, gy: result.gy, gray: gs.gray)
        edgeOverlay = makeEdgeOverlayImage(edges: result.edges, width: gs.width, height: gs.height)
        needsDisplay = true
        canvasDelegate?.canvasLoadedImage(name: imageName, width: gs.width, height: gs.height)
    }

    private func rebuildEdgesFromGray() {
        guard let em = edgeMap else { return }
        let result = computeEdges(gray: em.gray, width: em.width, height: em.height, threshold: edgeThreshold)
        edgeMap = EdgeMap(width: em.width, height: em.height,
                          edges: result.edges, gx: result.gx, gy: result.gy, gray: em.gray)
        edgeOverlay = makeEdgeOverlayImage(edges: result.edges, width: em.width, height: em.height)
        needsDisplay = true
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        guard let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL],
              let url = urls.first else { return false }
        loadImage(from: url)
        return true
    }
}
