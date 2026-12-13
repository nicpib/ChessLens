import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import simd

/// Grayscale, perspective-corrected top-down image of the board.
/// Row 0 is the rank-8 edge, column 0 is the a-file edge (White's point of view).
struct BoardImage {
    static let size = 256
    static var cell: Int { size / 8 }

    var pixels: [Float]   // normalised: zero mean, unit variance over the board

    func value(x: Int, y: Int) -> Float { pixels[y * Self.size + x] }

    /// Pixel rectangle for a square.
    static func cellRect(_ sq: Square) -> (x0: Int, y0: Int) {
        (sq.file * cell, (7 - sq.rank) * cell)
    }
}

/// 4×4 grid of block means over the inner part of each square. Robust to small misalignment
/// and sensor noise; changes strongly when a piece appears, leaves or is swapped.
struct SquareDescriptors {
    static let grid = 4
    var values: [[Float]]      // 64 × 16
    var texture: [Float]       // 64: std-dev inside the square (piece edges → high)
    var brightness: [Float]    // 64: mean inside the square

    init(image: BoardImage) {
        var values = [[Float]](repeating: [], count: 64)
        var texture = [Float](repeating: 0, count: 64)
        var brightness = [Float](repeating: 0, count: 64)
        let cell = BoardImage.cell
        let margin = cell / 6
        let inner = cell - 2 * margin
        let block = inner / Self.grid
        for sq in Square.all {
            let (x0, y0) = BoardImage.cellRect(sq)
            var desc = [Float](repeating: 0, count: Self.grid * Self.grid)
            var sum: Float = 0, sumSq: Float = 0, n: Float = 0
            for by in 0..<Self.grid {
                for bx in 0..<Self.grid {
                    var s: Float = 0
                    for y in 0..<block {
                        let row = (y0 + margin + by * block + y) * BoardImage.size
                        for x in 0..<block {
                            let v = image.pixels[row + x0 + margin + bx * block + x]
                            s += v
                            sumSq += v * v
                        }
                    }
                    sum += s
                    n += Float(block * block)
                    desc[by * Self.grid + bx] = s / Float(block * block)
                }
            }
            let mean = sum / n
            values[sq.index] = desc
            brightness[sq.index] = mean
            texture[sq.index] = sqrt(max(0, sumSq / n - mean * mean))
        }
        self.values = values
        self.texture = texture
        self.brightness = brightness
    }

    /// Per-square change magnitude between two descriptor sets.
    func change(from other: SquareDescriptors) -> [Float] {
        (0..<64).map { i in
            var d: Float = 0
            for k in 0..<values[i].count { d += abs(values[i][k] - other.values[i][k]) }
            d /= Float(values[i].count)
            return d + 0.5 * abs(texture[i] - other.texture[i])
        }
    }
}

/// Core Image helpers that warp regions of the raw camera frame.
final class BoardImager {
    let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// Converts a capturedImage pixel point (top-left origin) into Core Image coordinates.
    private func ci(_ p: CGPoint, height: CGFloat) -> CIVector { CIVector(x: p.x, y: height - p.y) }

    /// Perspective-corrects an arbitrary image quad (tl, tr, br, bl in pixels) to `size`.
    func warp(_ image: CIImage, tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint, size: CGSize) -> CIImage? {
        let h = image.extent.height
        guard let f = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(ci(tl, height: h), forKey: "inputTopLeft")
        f.setValue(ci(tr, height: h), forKey: "inputTopRight")
        f.setValue(ci(br, height: h), forKey: "inputBottomRight")
        f.setValue(ci(bl, height: h), forKey: "inputBottomLeft")
        guard let out = f.outputImage, out.extent.width > 1, out.extent.height > 1 else { return nil }
        let moved = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
        let scaled = moved.transformed(by: CGAffineTransform(scaleX: size.width / out.extent.width, y: size.height / out.extent.height))
        return scaled.cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Top-down grayscale board image. `quad` is the board corners in a1, h1, h8, a8 order.
    func boardImage(from pixelBuffer: CVPixelBuffer, quad: [CGPoint]) -> BoardImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let n = BoardImage.size
        // Top-left of the output is the a8 corner, top-right h8, bottom-right h1, bottom-left a1.
        guard let warped = warp(image, tl: quad[3], tr: quad[2], br: quad[1], bl: quad[0], size: CGSize(width: n, height: n)),
              let bytes = grayBytes(warped, width: n, height: n) else { return nil }
        var mean: Float = 0
        for b in bytes { mean += Float(b) }
        mean /= Float(bytes.count)
        var variance: Float = 0
        for b in bytes { let d = Float(b) - mean; variance += d * d }
        let std = max(4, sqrt(variance / Float(bytes.count)))
        return BoardImage(pixels: bytes.map { (Float($0) - mean) / std })
    }

    /// Renders a CIImage into 8-bit grayscale, row 0 = top.
    func grayBytes(_ image: CIImage, width: Int, height: Int) -> [UInt8]? {
        guard let cg = context.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height)) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    /// Upright crop of the piece standing on `sq`, built from a vertical billboard facing the
    /// camera, so the classifier sees pieces the same way regardless of phone orientation.
    func pieceCrop(pixelBuffer: CVPixelBuffer, board: BoardGeometry, square sq: Square,
                   camera: CameraSnapshot, size: CGSize = CGSize(width: 112, height: 224)) -> CGImage? {
        let s = board.squareSize
        let up = board.up
        let c = board.worldCenter(of: sq)
        var toCam = camera.position - c
        toCam -= up * simd_dot(toCam, up)
        guard simd_length(toCam) > 1e-4 else { return nil }
        let h = simd_normalize(toCam)
        let right = simd_normalize(simd_cross(up, h))
        let base = c + h * (0.45 * s) - up * (0.15 * s)
        let halfW = right * (0.55 * s)
        let height = up * (2.1 * s)
        let worldQuad = [base - halfW + height, base + halfW + height, base + halfW, base - halfW] // tl, tr, br, bl
        let px = worldQuad.compactMap { camera.project($0) }
        guard px.count == 4 else { return nil }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let warped = warp(image, tl: px[0], tr: px[1], br: px[2], bl: px[3], size: size) else { return nil }
        return context.createCGImage(warped, from: CGRect(origin: .zero, size: size))
    }
}

/// Integral image for O(1) rectangle sums, used by the grid-refinement search.
struct IntegralImage {
    let width: Int, height: Int
    private var table: [Double]

    init(values: [Float], width: Int, height: Int) {
        self.width = width
        self.height = height
        var t = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var rowSum = 0.0
            for x in 0..<width {
                rowSum += Double(values[y * width + x])
                t[(y + 1) * (width + 1) + x + 1] = t[y * (width + 1) + x + 1] + rowSum
            }
        }
        self.table = t
    }

    func mean(x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let ax = max(0, min(width, x0)), bx = max(0, min(width, x1))
        let ay = max(0, min(height, y0)), by = max(0, min(height, y1))
        guard bx > ax, by > ay else { return 0 }
        let w = width + 1
        let s = table[by * w + bx] - table[ay * w + bx] - table[by * w + ax] + table[ay * w + ax]
        return s / Double((bx - ax) * (by - ay))
    }
}
