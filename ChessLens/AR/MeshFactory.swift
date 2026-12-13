import Foundation
import RealityKit
import simd

/// Procedural meshes for the hologram (works on iOS 17, which lacks generateCone etc.).
enum MeshFactory {
    /// A tube swept along `path` with circular cross-section.
    static func tube(path: [SIMD3<Float>], radius: Float, segments: Int = 16) -> MeshResource? {
        guard path.count >= 2 else { return nil }
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var prevNormal = SIMD3<Float>(0, 1, 0)
        for (i, p) in path.enumerated() {
            let tangent: SIMD3<Float>
            if i == 0 { tangent = simd_normalize(path[1] - path[0]) }
            else if i == path.count - 1 { tangent = simd_normalize(path[i] - path[i - 1]) }
            else { tangent = simd_normalize(path[i + 1] - path[i - 1]) }
            // Parallel-transport frame to avoid twisting.
            var n = prevNormal - tangent * simd_dot(prevNormal, tangent)
            if simd_length(n) < 1e-4 { n = abs(tangent.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0) }
            n = simd_normalize(n)
            prevNormal = n
            let b = simd_normalize(simd_cross(tangent, n))
            for s in 0..<segments {
                let a = Float(s) / Float(segments) * 2 * .pi
                let dir = n * cos(a) + b * sin(a)
                positions.append(p + dir * radius)
                normals.append(dir)
            }
        }
        let rings = path.count
        for r in 0..<(rings - 1) {
            for s in 0..<segments {
                let a = UInt32(r * segments + s)
                let b = UInt32(r * segments + (s + 1) % segments)
                let c = UInt32((r + 1) * segments + s)
                let d = UInt32((r + 1) * segments + (s + 1) % segments)
                indices += [a, c, b, b, c, d]
            }
        }
        return generate(positions, normals, indices)
    }

    /// Cone with its base centred at `base` pointing to `tip`.
    static func cone(base: SIMD3<Float>, tip: SIMD3<Float>, radius: Float, segments: Int = 24) -> MeshResource? {
        let axis = simd_normalize(tip - base)
        let ref: SIMD3<Float> = abs(axis.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        let n = simd_normalize(simd_cross(axis, ref))
        let b = simd_cross(axis, n)
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for s in 0..<segments {
            let a0 = Float(s) / Float(segments) * 2 * .pi
            let a1 = Float(s + 1) / Float(segments) * 2 * .pi
            let d0 = n * cos(a0) + b * sin(a0), d1 = n * cos(a1) + b * sin(a1)
            let p0 = base + d0 * radius, p1 = base + d1 * radius
            let start = UInt32(positions.count)
            // side
            positions += [p0, p1, tip]
            normals += [simd_normalize(d0 + axis * 0.5), simd_normalize(d1 + axis * 0.5), axis]
            indices += [start, start + 2, start + 1]
            // base cap
            positions += [base, p1, p0]
            normals += [-axis, -axis, -axis]
            indices += [start + 3, start + 4, start + 5]
        }
        return generate(positions, normals, indices)
    }

    /// Flat ring in the local XZ plane (y = 0), facing up.
    static func annulus(inner: Float, outer: Float, segments: Int = 48) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for s in 0..<segments {
            let a = Float(s) / Float(segments) * 2 * .pi
            positions.append([cos(a) * inner, 0, sin(a) * inner])
            positions.append([cos(a) * outer, 0, sin(a) * outer])
            normals += [[0, 1, 0], [0, 1, 0]]
        }
        for s in 0..<segments {
            let i0 = UInt32(2 * s), o0 = i0 + 1
            let i1 = UInt32(2 * ((s + 1) % segments)), o1 = i1 + 1
            indices += [i0, i1, o0, o0, i1, o1]
            indices += [i0, o0, i1, o0, o1, i1] // back faces so it is visible from below too
        }
        return generate(positions, normals, indices)
    }

    /// Open cylinder (no caps) of height `h` along +Y, used for the light column.
    static func column(radius: Float, height: Float, segments: Int = 32) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for s in 0..<segments {
            let a = Float(s) / Float(segments) * 2 * .pi
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            positions += [d * radius, d * radius + [0, height, 0]]
            normals += [d, d]
        }
        for s in 0..<segments {
            let a = UInt32(2 * s), b = a + 1
            let c = UInt32(2 * ((s + 1) % segments)), d = c + 1
            indices += [a, b, c, c, b, d, a, c, b, c, d, b]
        }
        return generate(positions, normals, indices)
    }

    /// Quad outline (frame) given four corners on the board plane.
    static func outline(_ corners: [SIMD3<Float>], width: Float) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        let center = corners.reduce(SIMD3<Float>(repeating: 0), +) / Float(corners.count)
        for i in 0..<corners.count {
            let p = corners[i]
            let inward = simd_normalize(center - p)
            positions += [p, p + inward * width * 1.414]
            normals += [[0, 1, 0], [0, 1, 0]]
        }
        let n = corners.count
        for i in 0..<n {
            let o0 = UInt32(2 * i), i0 = o0 + 1
            let o1 = UInt32(2 * ((i + 1) % n)), i1 = o1 + 1
            indices += [o0, i0, o1, o1, i0, i1, o0, o1, i0, o1, i1, i0]
        }
        return generate(positions, normals, indices)
    }

    /// Filled quad from four corners.
    static func quad(_ c: [SIMD3<Float>]) -> MeshResource? {
        generate(c, Array(repeating: [0, 1, 0], count: 4), [0, 2, 1, 0, 3, 2, 0, 1, 2, 0, 2, 3])
    }

    private static func generate(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ indices: [UInt32]) -> MeshResource? {
        var d = MeshDescriptor(name: "holo")
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(normals)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }
}
