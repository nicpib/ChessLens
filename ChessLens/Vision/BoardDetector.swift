import ARKit
import CoreVideo
import Foundation
import Vision
import simd

/// Finds the physical board in a camera frame and lifts it into 3D world space.
///  1. Vision rectangle detection finds the board outline in the image.
///  2. Each corner is ray-cast onto the real table surface (LiDAR-assisted on iPhone 15 Pro).
///  3. A checker-pattern / grid-line search trims any wooden border so the quad matches the 8×8 grid.
final class BoardDetector {
    private let imager: BoardImager

    init(imager: BoardImager) { self.imager = imager }

    /// All quadrilaterals in the frame that could be a board outline, largest first, as image
    /// pixel corners (bl, br, tr, tl). Vision often reports the table, a book or a single square
    /// too, so callers must check each one with `chessboardScore`.
    func detectCandidates(in pixelBuffer: CVPixelBuffer, imageSize: CGSize) -> [[CGPoint]] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.2        // a square board seen at a low angle is very flat
        request.maximumAspectRatio = 1.0
        request.minimumSize = 0.12
        request.maximumObservations = 16
        request.quadratureTolerance = 45
        request.minimumConfidence = 0.25
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([request])
        let obs = request.results ?? []
        func area(_ o: VNRectangleObservation) -> CGFloat {
            let p = [o.topLeft, o.topRight, o.bottomRight, o.bottomLeft]
            var a: CGFloat = 0
            for i in 0..<4 { let j = (i + 1) % 4; a += p[i].x * p[j].y - p[j].x * p[i].y }
            return abs(a) / 2
        }
        // Vision: normalised, origin bottom-left → pixels, origin top-left.
        return obs.sorted { area($0) > area($1) }.map { o in
            [o.bottomLeft, o.bottomRight, o.topRight, o.topLeft].map {
                CGPoint(x: $0.x * imageSize.width, y: (1 - $0.y) * imageSize.height)
            }
        }
    }

    /// How much an image quad looks like an 8×8 checkerboard: light/dark contrast between the two
    /// square colours (robust medians, so pieces don't spoil it) times how consistently the
    /// squares alternate. ~0 for a plain rectangle, > 0.35 for a real board.
    func chessboardScore(pixelBuffer: CVPixelBuffer, quad: [CGPoint]) -> Float {
        guard let img = imager.boardImage(from: pixelBuffer, quad: quad) else { return 0 }
        let d = SquareDescriptors(image: img)
        // Grid may be offset by a wooden border, so also try a slightly shrunk quad.
        var best: Float = 0
        for inset in [0.0, 0.04, 0.08] as [CGFloat] {
            let q = inset == 0 ? quad : Self.shrink(quad, by: inset)
            let desc: SquareDescriptors
            if inset == 0 { desc = d } else {
                guard let i2 = imager.boardImage(from: pixelBuffer, quad: q) else { continue }
                desc = SquareDescriptors(image: i2)
            }
            best = max(best, Self.checkerScore(desc))
        }
        return best
    }

    static func checkerScore(_ d: SquareDescriptors) -> Float {
        var even: [Float] = [], odd: [Float] = []
        for sq in Square.all {
            if (sq.file + sq.rank) % 2 == 0 { even.append(d.brightness[sq.index]) } else { odd.append(d.brightness[sq.index]) }
        }
        even.sort(); odd.sort()
        let me = even[16], mo = odd[16]
        let contrast = abs(me - mo)
        let mid = (me + mo) / 2
        let evenDark = me < mo
        var agree = 0
        for sq in Square.all {
            let isEven = (sq.file + sq.rank) % 2 == 0
            let dark = d.brightness[sq.index] < mid
            if dark == (isEven == evenDark) { agree += 1 }
        }
        let consistency = Float(agree) / 64       // 0.5 = random, 1 = perfect checkerboard
        return contrast * max(0, (consistency - 0.5) * 2)
    }

    static func shrink(_ q: [CGPoint], by f: CGFloat) -> [CGPoint] {
        let c = CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4)
        return q.map { CGPoint(x: $0.x + (c.x - $0.x) * f, y: $0.y + (c.y - $0.y) * f) }
    }

    /// Casts image corners onto the table. Returns world points in the same order.
    func liftToWorld(_ imageCorners: [CGPoint], camera: CameraSnapshot, session: ARSession) -> [SIMD3<Float>]? {
        var out: [SIMD3<Float>] = []
        for p in imageCorners {
            let ray = camera.ray(throughPixel: p)
            let targets: [(ARRaycastQuery.Target, ARRaycastQuery.TargetAlignment)] = [
                (.existingPlaneGeometry, .horizontal), (.estimatedPlane, .horizontal),
                (.existingPlaneInfinite, .horizontal), (.estimatedPlane, .any)]
            var found: ARRaycastResult?
            for (target, alignment) in targets {
                let query = ARRaycastQuery(origin: ray.origin, direction: ray.direction, allowing: target, alignment: alignment)
                if let hit = session.raycast(query).first { found = hit; break }
            }
            guard let hit = found else { return nil }
            let t = hit.worldTransform.columns.3
            out.append(SIMD3(t.x, t.y, t.z))
        }
        // Force the four points onto one plane (mean height) – the board is flat.
        let meanY = out.map(\.y).reduce(0, +) / 4
        return out.map { SIMD3($0.x, meanY, $0.z) }
    }

    /// Labels world corners so the edge nearest the camera is the rank-1 edge (a1 on the left)
    /// and the order is a1, h1, h8, a8 (counter-clockwise from above).
    func initialLabeling(_ world: [SIMD3<Float>], cameraPosition cam: SIMD3<Float>) -> [SIMD3<Float>] {
        let ccw = BoardGeometry.orderedCounterClockwise(world)
        var bestStart = 0
        var bestDist = Float.greatestFiniteMagnitude
        for i in 0..<4 {
            let mid = (ccw[i] + ccw[(i + 1) % 4]) / 2
            let d = simd_distance(mid, cam)
            if d < bestDist { bestDist = d; bestStart = i }
        }
        return (0..<4).map { ccw[($0 + bestStart) % 4] }
    }

    /// Trims a border around the playing grid by maximising checkerboard contrast and grid-line
    /// alignment over symmetric insets.
    func refine(_ board: BoardGeometry, pixelBuffer: CVPixelBuffer, camera: CameraSnapshot) -> BoardGeometry {
        guard let quad = board.imageQuad(camera: camera, margin: 40),
              let img = imager.boardImage(from: pixelBuffer, quad: quad) else { return board }
        let n = BoardImage.size
        let integral = IntegralImage(values: img.pixels, width: n, height: n)
        var gx = [Float](repeating: 0, count: n * n), gy = [Float](repeating: 0, count: n * n)
        for y in 0..<(n - 1) {
            for x in 0..<(n - 1) {
                let v = img.pixels[y * n + x]
                gx[y * n + x] = abs(img.pixels[y * n + x + 1] - v)
                gy[y * n + x] = abs(img.pixels[(y + 1) * n + x] - v)
            }
        }
        let igx = IntegralImage(values: gx, width: n, height: n)
        let igy = IntegralImage(values: gy, width: n, height: n)

        func score(tx: Double, ty: Double) -> Double {
            let ax = tx * Double(n), bx = (1 - tx) * Double(n)
            let ay = ty * Double(n), by = (1 - ty) * Double(n)
            let cw = (bx - ax) / 8, ch = (by - ay) / 8
            var even: [Double] = [], odd: [Double] = []
            for r in 0..<8 {
                for f in 0..<8 {
                    let x0 = Int(ax + (Double(f) + 0.2) * cw), x1 = Int(ax + (Double(f) + 0.8) * cw)
                    let y0 = Int(ay + (Double(r) + 0.2) * ch), y1 = Int(ay + (Double(r) + 0.8) * ch)
                    let m = integral.mean(x0: x0, y0: y0, x1: x1, y1: y1)
                    if (r + f) % 2 == 0 { even.append(m) } else { odd.append(m) }
                }
            }
            even.sort(); odd.sort()
            let contrast = abs(even[even.count / 2] - odd[odd.count / 2])
            var lines = 0.0
            for i in 0...8 {
                let x = Int(ax + Double(i) * cw), y = Int(ay + Double(i) * ch)
                lines += igx.mean(x0: x - 1, y0: Int(ay), x1: x + 1, y1: Int(by))
                lines += igy.mean(x0: Int(ax), y0: y - 1, x1: Int(bx), y1: y + 1)
            }
            let base = (igx.mean(x0: Int(ax), y0: Int(ay), x1: Int(bx), y1: Int(by)) +
                        igy.mean(x0: Int(ax), y0: Int(ay), x1: Int(bx), y1: Int(by))) / 2
            let lineScore = base > 1e-6 ? (lines / 18) / base : 0
            return contrast + 0.35 * lineScore
        }

        var best = (tx: 0.0, ty: 0.0, s: score(tx: 0, ty: 0))
        var tx = 0.0
        while tx <= 0.14 {
            var ty = 0.0
            while ty <= 0.14 {
                let s = score(tx: tx, ty: ty)
                if s > best.s { best = (tx, ty, s) }
                ty += 0.004
            }
            tx += 0.004
        }
        guard best.tx > 0 || best.ty > 0 else { return board }
        return board.inset(fileFraction: Float(best.tx), rankFraction: Float(best.ty))
    }
}

/// Works out where White sits from a starting-position layout: the two ranks on each piece side
/// are textured (occupied), and the brighter pair is White's.
enum OrientationDetector {
    /// Quarter turns to apply to the current corner labeling so White ends up on ranks 1–2,
    /// or nil if the board does not look like a starting setup.
    static func quarterTurnsForWhite(_ d: SquareDescriptors) -> Int? {
        func mean(_ squares: [Square], _ values: [Float]) -> Float {
            squares.map { values[$0.index] }.reduce(0, +) / Float(squares.count)
        }
        let bottom = Square.all.filter { $0.rank <= 1 }
        let top = Square.all.filter { $0.rank >= 6 }
        let left = Square.all.filter { $0.file <= 1 }
        let right = Square.all.filter { $0.file >= 6 }
        let middleRanks = Square.all.filter { (2...5).contains($0.rank) }
        let middleFiles = Square.all.filter { (2...5).contains($0.file) }

        let rankAxis = mean(bottom, d.texture) + mean(top, d.texture) - 2 * mean(middleRanks, d.texture)
        let fileAxis = mean(left, d.texture) + mean(right, d.texture) - 2 * mean(middleFiles, d.texture)
        guard max(rankAxis, fileAxis) > 0.15 else { return nil }

        if rankAxis >= fileAxis {
            return mean(bottom, d.brightness) >= mean(top, d.brightness) ? 0 : 2
        } else {
            return mean(right, d.brightness) >= mean(left, d.brightness) ? 1 : 3
        }
    }

    /// On a correctly labelled board a1 is dark: compare empty middle squares by colour.
    static func darkSquareCheckPasses(_ d: SquareDescriptors) -> Bool {
        let middle = Square.all.filter { (2...5).contains($0.rank) }
        let dark = middle.filter { !$0.isLight }.map { d.brightness[$0.index] }
        let light = middle.filter { $0.isLight }.map { d.brightness[$0.index] }
        return dark.reduce(0, +) / Float(dark.count) < light.reduce(0, +) / Float(light.count)
    }
}
