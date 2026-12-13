import CoreGraphics
import Foundation
import simd

/// Camera parameters captured from an ARFrame, enough to project world points into the raw
/// (sensor-oriented, landscape) `capturedImage` and to cast rays out of it.
struct CameraSnapshot {
    let transform: simd_float4x4      // camera → world
    let intrinsics: simd_float3x3     // pixels, for `imageResolution`
    let imageResolution: CGSize

    var position: SIMD3<Float> { SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z) }

    /// Projects a world point into capturedImage pixel coordinates (origin top-left).
    /// Returns nil if the point is behind the camera.
    func project(_ world: SIMD3<Float>) -> CGPoint? {
        let p = transform.inverse * SIMD4(world, 1)
        let depth = -p.z
        guard depth > 0.01 else { return nil }
        let fx = intrinsics[0][0], fy = intrinsics[1][1]
        let cx = intrinsics[2][0], cy = intrinsics[2][1]
        let u = cx + fx * p.x / depth
        let v = cy - fy * p.y / depth
        return CGPoint(x: CGFloat(u), y: CGFloat(v))
    }

    /// World-space ray through a capturedImage pixel.
    func ray(throughPixel px: CGPoint) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let fx = intrinsics[0][0], fy = intrinsics[1][1]
        let cx = intrinsics[2][0], cy = intrinsics[2][1]
        let dirCam = SIMD4<Float>((Float(px.x) - cx) / fx, -(Float(px.y) - cy) / fy, -1, 0)
        let dirWorld = transform * dirCam
        return (position, simd_normalize(SIMD3(dirWorld.x, dirWorld.y, dirWorld.z)))
    }
}

/// The physical chessboard's playing area, stored relative to an ARAnchor so that ARKit's map
/// refinements move it with the world. Corners are the outer corners of the 8×8 grid:
/// [0] = a1 corner, [1] = h1 corner, [2] = h8 corner, [3] = a8 corner.
struct BoardGeometry {
    var anchorTransform: simd_float4x4
    /// Corners in anchor-local coordinates.
    var localCorners: [SIMD3<Float>]

    // MARK: Construction

    /// Builds a board from four world-space corners in a1, h1, h8, a8 order.
    /// The anchor sits at the board centre: +X toward the h-file, +Y up, −Z toward rank 8.
    init(worldCorners c: [SIMD3<Float>]) {
        precondition(c.count == 4)
        let center = (c[0] + c[1] + c[2] + c[3]) / 4
        let fileDir = simd_normalize((c[1] - c[0]) + (c[2] - c[3]))
        let rankDir = simd_normalize((c[3] - c[0]) + (c[2] - c[1]))
        let up = simd_normalize(simd_cross(fileDir, rankDir))
        let z = simd_normalize(simd_cross(fileDir, up))          // == −rank direction, orthogonalised
        let x = simd_normalize(simd_cross(up, z))
        let m = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(up, 0), SIMD4(z, 0), SIMD4(center, 1)))
        self.anchorTransform = m
        let inv = m.inverse
        self.localCorners = c.map { w in
            let l = inv * SIMD4(w, 1)
            return SIMD3(l.x, 0, l.z)   // flatten onto the board plane
        }
    }

    init(anchorTransform: simd_float4x4, localCorners: [SIMD3<Float>]) {
        self.anchorTransform = anchorTransform
        self.localCorners = localCorners
    }

    /// Ensures the corner order is counter-clockwise seen from above (a1→h1→h8→a8),
    /// which is required for files and ranks not to be mirrored.
    static func orderedCounterClockwise(_ c: [SIMD3<Float>], worldUp: SIMD3<Float> = [0, 1, 0]) -> [SIMD3<Float>] {
        let n = simd_cross(c[1] - c[0], c[3] - c[0])
        return simd_dot(n, worldUp) >= 0 ? c : [c[0], c[3], c[2], c[1]]
    }

    // MARK: Coordinates

    var worldCorners: [SIMD3<Float>] { localCorners.map { toWorld($0) } }
    var up: SIMD3<Float> { simd_normalize(SIMD3(anchorTransform.columns.1.x, anchorTransform.columns.1.y, anchorTransform.columns.1.z)) }

    var squareSize: Float {
        let c = localCorners
        let w = (simd_distance(c[0], c[1]) + simd_distance(c[3], c[2])) / 2
        let h = (simd_distance(c[0], c[3]) + simd_distance(c[1], c[2])) / 2
        return (w + h) / 16
    }

    func toWorld(_ local: SIMD3<Float>) -> SIMD3<Float> {
        let w = anchorTransform * SIMD4(local, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    /// Bilinear point on the board in local coordinates. `u` runs 0…8 from the a-file edge to the
    /// h-file edge, `v` runs 0…8 from the rank-1 edge to the rank-8 edge.
    func localPoint(u: Float, v: Float, height: Float = 0) -> SIMD3<Float> {
        let s = u / 8, t = v / 8
        let c = localCorners
        let bottom = c[0] + (c[1] - c[0]) * s
        let top = c[3] + (c[2] - c[3]) * s
        return bottom + (top - bottom) * t + SIMD3(0, height, 0)
    }

    func worldPoint(u: Float, v: Float, height: Float = 0) -> SIMD3<Float> {
        toWorld(localPoint(u: u, v: v, height: height))
    }

    func localCenter(of sq: Square, height: Float = 0) -> SIMD3<Float> {
        localPoint(u: Float(sq.file) + 0.5, v: Float(sq.rank) + 0.5, height: height)
    }

    func worldCenter(of sq: Square, height: Float = 0) -> SIMD3<Float> {
        toWorld(localCenter(of: sq, height: height))
    }

    /// Relabels the corners by `quarterTurns` × 90° (used when White turns out to sit elsewhere).
    func rotated(quarterTurns k: Int) -> BoardGeometry {
        let kk = ((k % 4) + 4) % 4
        let world = worldCorners
        let newWorld = (0..<4).map { world[($0 + kk) % 4] }
        return BoardGeometry(worldCorners: newWorld)
    }

    /// Shrinks (or grows) the grid symmetrically: inset is a fraction of the full side per edge.
    func inset(fileFraction fx: Float, rankFraction fy: Float) -> BoardGeometry {
        let u0 = 8 * fx, u1 = 8 * (1 - fx), v0 = 8 * fy, v1 = 8 * (1 - fy)
        let corners = [worldPoint(u: u0, v: v0), worldPoint(u: u1, v: v0), worldPoint(u: u1, v: v1), worldPoint(u: u0, v: v1)]
        return BoardGeometry(worldCorners: corners)
    }

    /// Image quad of the board in capturedImage pixels (a1, h1, h8, a8), or nil if not fully visible.
    func imageQuad(camera: CameraSnapshot, margin: CGFloat = 0) -> [CGPoint]? {
        let pts = worldCorners.compactMap { camera.project($0) }
        guard pts.count == 4 else { return nil }
        let bounds = CGRect(origin: .zero, size: camera.imageResolution).insetBy(dx: -margin, dy: -margin)
        guard pts.allSatisfy({ bounds.contains($0) }) else { return nil }
        return pts
    }

    /// Board-grid direction (file, rank steps) that points away from the camera; tall pieces
    /// visually spill onto the square in this direction.
    func awayFromCamera(camera: CameraSnapshot) -> (df: Int, dr: Int) {
        let inv = anchorTransform.inverse
        let camLocal4 = inv * SIMD4(camera.position, 1)
        let camLocal = SIMD2(camLocal4.x, camLocal4.z)
        let dir = -simd_normalize(camLocal)  // from camera toward board centre, in local XZ
        // local +X = toward h-file (file +1); local −Z = toward rank 8 (rank +1)
        let fileComp = dir.x, rankComp = -dir.y
        let angle = atan2(rankComp, fileComp)
        let octant = Int((angle / (.pi / 4)).rounded())
        let table: [Int: (Int, Int)] = [0: (1, 0), 1: (1, 1), 2: (0, 1), 3: (-1, 1), 4: (-1, 0), -4: (-1, 0), -3: (-1, -1), -2: (0, -1), -1: (1, -1)]
        let d = table[octant] ?? (0, 1)
        return (d.0, d.1)
    }

    /// Intersection of a ray with the board plane, in world coordinates.
    func intersect(rayOrigin o: SIMD3<Float>, direction d: SIMD3<Float>) -> SIMD3<Float>? {
        let p0 = SIMD3(anchorTransform.columns.3.x, anchorTransform.columns.3.y, anchorTransform.columns.3.z)
        let n = up
        let denom = simd_dot(d, n)
        guard abs(denom) > 1e-5 else { return nil }
        let t = simd_dot(p0 - o, n) / denom
        guard t > 0 else { return nil }
        return o + d * t
    }
}
