// Generates a handful of procedural test images for the tactile viewer.
// Run from the repo root:
//   swift scripts/generate-test-images.swift
import AppKit
import CoreGraphics

let outDir = URL(fileURLWithPath: "Images")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let W = 1280
let H = 800

func saveImage(_ cg: CGImage, named name: String) {
    let url = outDir.appendingPathComponent(name)
    let rep = NSBitmapImageRep(cgImage: cg)
    if let data = rep.representation(using: .png, properties: [:]) {
        do { try data.write(to: url); print("wrote \(url.path)") }
        catch { print("write failed \(name): \(error)") }
    }
}

func makeContext(_ w: Int, _ h: Int) -> CGContext {
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setStrokeColor(CGColor(red: 0.10, green: 0.10, blue: 0.10, alpha: 1))
    ctx.setFillColor(CGColor(red: 0.10, green: 0.10, blue: 0.10, alpha: 1))
    return ctx
}

// 1. Vertical stripes — perfect test for the direction filter
//    (vertical motion = quiet, horizontal motion = many crossings)
do {
    let ctx = makeContext(W, H)
    let stripeW = 36
    var x = 0
    while x < W {
        ctx.fill(CGRect(x: x, y: 0, width: stripeW / 2, height: H))
        x += stripeW
    }
    saveImage(ctx.makeImage()!, named: "test_stripes_vertical.png")
}

// 2. Concentric circles — radial motion crosses lots of rings,
//    motion along a ring stays quiet
do {
    let ctx = makeContext(W, H)
    ctx.setLineWidth(8)
    let cx = Double(W) / 2, cy = Double(H) / 2
    let maxR = (cx * cx + cy * cy).squareRoot()
    var r: Double = 30
    while r < maxR {
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        r += 36
    }
    saveImage(ctx.makeImage()!, named: "test_concentric_circles.png")
}

// 3. Brick wall — lots of perpendicular edges, offset rows
do {
    let ctx = makeContext(W, H)
    ctx.setLineWidth(5)
    let bw = 120, bh = 50
    var y = 0
    var offset = 0
    while y < H {
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: W, y: y))
        ctx.strokePath()
        var x = -offset
        while x < W {
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y + bh))
            ctx.strokePath()
            x += bw
        }
        offset = (offset + bw / 2) % bw
        y += bh
    }
    saveImage(ctx.makeImage()!, named: "test_brick_wall.png")
}

// 4. Cross-hatching — 45° crossing lines
do {
    let ctx = makeContext(W, H)
    ctx.setLineWidth(4)
    let s = 26
    var d = -H
    while d < W + H {
        ctx.move(to: CGPoint(x: d, y: 0))
        ctx.addLine(to: CGPoint(x: d + H, y: H))
        ctx.strokePath()
        d += s
    }
    d = -H
    while d < W + H {
        ctx.move(to: CGPoint(x: d, y: 0))
        ctx.addLine(to: CGPoint(x: d - H, y: H))
        ctx.strokePath()
        d += s
    }
    saveImage(ctx.makeImage()!, named: "test_cross_hatch.png")
}

// 5. Random stippling — chaotic high edge density
do {
    let ctx = makeContext(W, H)
    var rng = SystemRandomNumberGenerator()
    let count = 5000
    for _ in 0..<count {
        let x = Int.random(in: 0..<W, using: &rng)
        let y = Int.random(in: 0..<H, using: &rng)
        let r = Int.random(in: 3...8, using: &rng)
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    saveImage(ctx.makeImage()!, named: "test_stippling.png")
}

// 6. Wavy horizontal bands — like topographic lines
do {
    let ctx = makeContext(W, H)
    ctx.setLineWidth(5)
    let bandH: Double = 50
    var baseY: Double = bandH / 2
    while baseY < Double(H) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: baseY))
        let amp = 18.0
        let freq = 0.012
        var x: Double = 0
        while x <= Double(W) {
            let y = baseY + sin(x * freq + baseY * 0.05) * amp
            ctx.addLine(to: CGPoint(x: x, y: y))
            x += 4
        }
        ctx.strokePath()
        baseY += bandH
    }
    saveImage(ctx.makeImage()!, named: "test_wavy_topo.png")
}

print("done.")
