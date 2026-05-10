import AppKit
import CoreGraphics

struct EdgeMap {
    let width: Int
    let height: Int
    let edges: [Bool]   // row-major; row 0 = top of image (CG convention)
    let gx: [Int16]     // Sobel gradient, image x (positive = brightness increases →)
    let gy: [Int16]     // Sobel gradient, image y (positive = brightness increases ↓)
    let gray: [UInt8]   // kept for re-thresholding

    func sample(x: Int, y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return edges[y * width + x]
    }

    func sampleGradient(x: Int, y: Int) -> (gx: Int, gy: Int) {
        guard x >= 0, x < width, y >= 0, y < height else { return (0, 0) }
        return (Int(gx[y * width + x]), Int(gy[y * width + x]))
    }
}

func loadGrayscale(from cg: CGImage) -> (gray: [UInt8], width: Int, height: Int)? {
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h)
    let cs = CGColorSpaceCreateDeviceGray()
    guard let ctx = data.withUnsafeMutableBytes({ ptr in
        CGContext(data: ptr.baseAddress, width: w, height: h,
                  bitsPerComponent: 8, bytesPerRow: w, space: cs,
                  bitmapInfo: CGImageAlphaInfo.none.rawValue)
    }) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (data, w, h)
}

func computeEdges(gray: [UInt8], width w: Int, height h: Int, threshold: Int)
    -> (edges: [Bool], gx: [Int16], gy: [Int16])
{
    var edges = [Bool](repeating: false, count: w * h)
    var gxs = [Int16](repeating: 0, count: w * h)
    var gys = [Int16](repeating: 0, count: w * h)
    guard w >= 3, h >= 3 else { return (edges, gxs, gys) }
    gray.withUnsafeBufferPointer { g in
        for y in 1..<(h - 1) {
            let row0 = (y - 1) * w
            let row1 = y * w
            let row2 = (y + 1) * w
            for x in 1..<(w - 1) {
                let p00 = Int(g[row0 + x - 1]), p01 = Int(g[row0 + x]), p02 = Int(g[row0 + x + 1])
                let p10 = Int(g[row1 + x - 1]),                          p12 = Int(g[row1 + x + 1])
                let p20 = Int(g[row2 + x - 1]), p21 = Int(g[row2 + x]), p22 = Int(g[row2 + x + 1])
                let gx = -p00 - 2*p10 - p20 + p02 + 2*p12 + p22
                let gy = -p00 - 2*p01 - p02 + p20 + 2*p21 + p22
                let mag = abs(gx) + abs(gy)        // L1 approx; faster than sqrt
                let idx = row1 + x
                edges[idx] = mag > threshold
                gxs[idx] = Int16(clamping: gx)
                gys[idx] = Int16(clamping: gy)
            }
        }
    }
    return (edges, gxs, gys)
}

func makeEdgeOverlayImage(edges: [Bool], width w: Int, height h: Int) -> CGImage? {
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<edges.count where edges[i] {
        let off = i * 4
        rgba[off + 0] = 255
        rgba[off + 1] = 40
        rgba[off + 2] = 40
        rgba[off + 3] = 220
    }
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
    let info: CGBitmapInfo = [
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        CGBitmapInfo.byteOrder32Big,
    ]
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: w * 4, space: cs, bitmapInfo: info,
                   provider: provider, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)
}
