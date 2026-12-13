import ARKit
import Combine
import RealityKit
import UIKit
import simd

/// Draws the holographic move hint, anchored to the physical board through an ARAnchor:
/// a glowing arc arrow from the piece to its destination, a light column + ring around the piece
/// that must move, a pulsing destination marker, and an optional board outline.
final class HologramRenderer {
    private weak var arView: ARView?
    private var anchorEntity: AnchorEntity?
    private let outlineEntity = Entity()
    private let hintEntity = Entity()
    private var pulsing: [(Entity, Float)] = []          // entity, base scale
    private var particles: [(ModelEntity, Float)] = []   // entity, phase
    private var path: [SIMD3<Float>] = []
    private var updateSubscription: Cancellable?
    private var clock: Float = 0

    static let core = UIColor(red: 0.45, green: 0.95, blue: 1.0, alpha: 1)
    static let glow = UIColor(red: 0.10, green: 0.62, blue: 1.0, alpha: 1)

    init(arView: ARView) {
        self.arView = arView
        updateSubscription = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(Float(event.deltaTime))
        }
    }

    private static func material(_ color: UIColor, _ opacity: Float) -> UnlitMaterial {
        var m = UnlitMaterial(color: color)
        m.blending = .transparent(opacity: .init(scale: opacity))
        return m
    }

    // MARK: Anchoring

    func attach(to anchor: ARAnchor, board: BoardGeometry, showOutline: Bool) {
        detach()
        guard let arView else { return }
        let a = AnchorEntity(anchor: anchor)
        a.addChild(outlineEntity)
        a.addChild(hintEntity)
        arView.scene.addAnchor(a)
        anchorEntity = a
        rebuildOutline(board: board)
        outlineEntity.isEnabled = showOutline
    }

    func detach() {
        clearHint()
        outlineEntity.children.removeAll()
        if let a = anchorEntity { arView?.scene.removeAnchor(a) }
        anchorEntity = nil
    }

    func setOutlineVisible(_ v: Bool) { outlineEntity.isEnabled = v }
    func setHintVisible(_ v: Bool) { hintEntity.isEnabled = v }

    private func rebuildOutline(board: BoardGeometry) {
        outlineEntity.children.removeAll()
        let s = board.squareSize
        let lifted = board.localCorners.map { $0 + SIMD3(0, 0.0015, 0) }
        if let mesh = MeshFactory.outline(lifted, width: 0.06 * s) {
            outlineEntity.addChild(ModelEntity(mesh: mesh, materials: [Self.material(Self.glow, 0.55)]))
        }
        // Faint file/rank tick lines so alignment can be judged at a glance.
        for i in 1..<8 {
            let fi = Float(i)
            let lines = [
                [board.localPoint(u: fi, v: 0, height: 0.001), board.localPoint(u: fi, v: 8, height: 0.001)],
                [board.localPoint(u: 0, v: fi, height: 0.001), board.localPoint(u: 8, v: fi, height: 0.001)],
            ]
            for l in lines {
                if let mesh = MeshFactory.tube(path: l, radius: 0.012 * s, segments: 6) {
                    outlineEntity.addChild(ModelEntity(mesh: mesh, materials: [Self.material(Self.glow, 0.18)]))
                }
            }
        }
    }

    // MARK: Move hint

    func clearHint() {
        hintEntity.children.removeAll()
        pulsing.removeAll()
        particles.removeAll()
        path.removeAll()
    }

    func showHint(move: Move, isCapture: Bool, board: BoardGeometry) {
        clearHint()
        let s = board.squareSize
        let up = SIMD3<Float>(0, 1, 0)

        // 1. Source: ring + light column around the piece that must move.
        let src = board.localCenter(of: move.from)
        let srcRoot = Entity()
        srcRoot.position = src + up * 0.003
        if let ring = MeshFactory.annulus(inner: 0.34 * s, outer: 0.46 * s) {
            srcRoot.addChild(ModelEntity(mesh: ring, materials: [Self.material(Self.core, 0.9)]))
        }
        if let col = MeshFactory.column(radius: 0.44 * s, height: 1.7 * s) {
            srcRoot.addChild(ModelEntity(mesh: col, materials: [Self.material(Self.glow, 0.16)]))
        }
        if let inner = MeshFactory.column(radius: 0.40 * s, height: 0.5 * s) {
            srcRoot.addChild(ModelEntity(mesh: inner, materials: [Self.material(Self.core, 0.22)]))
        }
        hintEntity.addChild(srcRoot)
        pulsing.append((srcRoot, 1))

        // 2. Destination: filled square, glowing frame and pulsing target ring.
        let f = Float(move.to.file), r = Float(move.to.rank)
        let squareCorners = [board.localPoint(u: f + 0.04, v: r + 0.04, height: 0.002),
                             board.localPoint(u: f + 0.96, v: r + 0.04, height: 0.002),
                             board.localPoint(u: f + 0.96, v: r + 0.96, height: 0.002),
                             board.localPoint(u: f + 0.04, v: r + 0.96, height: 0.002)]
        if let fill = MeshFactory.quad(squareCorners) {
            hintEntity.addChild(ModelEntity(mesh: fill, materials: [Self.material(Self.glow, isCapture ? 0.32 : 0.2)]))
        }
        if let frame = MeshFactory.outline(squareCorners, width: 0.07 * s) {
            hintEntity.addChild(ModelEntity(mesh: frame, materials: [Self.material(Self.core, 0.95)]))
        }
        let dst = board.localCenter(of: move.to)
        let target = Entity()
        target.position = dst + up * 0.004
        if let ring = MeshFactory.annulus(inner: 0.22 * s, outer: 0.3 * s) {
            target.addChild(ModelEntity(mesh: ring, materials: [Self.material(Self.core, 0.85)]))
        }
        if isCapture, let ring2 = MeshFactory.annulus(inner: 0.36 * s, outer: 0.42 * s) {
            target.addChild(ModelEntity(mesh: ring2, materials: [Self.material(Self.core, 0.6)]))
        }
        hintEntity.addChild(target)
        pulsing.append((target, 1.1))

        // 3. Arc arrow from above the piece to just above the destination square.
        let p0 = src + up * (1.15 * s)
        let p2 = dst + up * (0.12 * s)
        let dist = simd_distance(p0, p2)
        let p1 = (p0 + p2) / 2 + up * max(0.7 * s, 0.32 * dist)
        let samples = 48
        let bezier: [SIMD3<Float>] = (0...samples).map { i in
            let t = Float(i) / Float(samples)
            let a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t
            return p0 * a + p1 * b + p2 * c
        }
        // Cut the shaft where the head begins.
        let headLength = 0.5 * s
        var shaft: [SIMD3<Float>] = [bezier[0]]
        var remaining: Float = 0
        for i in stride(from: bezier.count - 1, to: 0, by: -1) {
            remaining += simd_distance(bezier[i], bezier[i - 1])
            if remaining >= headLength {
                shaft = Array(bezier[0...(i - 1)])
                break
            }
        }
        if shaft.count < 2 { shaft = Array(bezier.prefix(2)) }
        path = shaft
        if let coreMesh = MeshFactory.tube(path: shaft, radius: 0.055 * s) {
            hintEntity.addChild(ModelEntity(mesh: coreMesh, materials: [Self.material(Self.core, 0.95)]))
        }
        if let glowMesh = MeshFactory.tube(path: shaft, radius: 0.14 * s) {
            hintEntity.addChild(ModelEntity(mesh: glowMesh, materials: [Self.material(Self.glow, 0.2)]))
        }
        if let headBase = shaft.last {
            if let head = MeshFactory.cone(base: headBase, tip: p2, radius: 0.2 * s) {
                hintEntity.addChild(ModelEntity(mesh: head, materials: [Self.material(Self.core, 0.95)]))
            }
            if let headGlow = MeshFactory.cone(base: headBase - simd_normalize(p2 - headBase) * 0.05 * s, tip: p2 + simd_normalize(p2 - headBase) * 0.06 * s, radius: 0.3 * s) {
                hintEntity.addChild(ModelEntity(mesh: headGlow, materials: [Self.material(Self.glow, 0.22)]))
            }
        }

        // 4. Energy particles flowing along the arrow.
        for k in 0..<6 {
            let sphere = ModelEntity(mesh: .generateSphere(radius: 0.07 * s), materials: [Self.material(.white, 0.9)])
            hintEntity.addChild(sphere)
            particles.append((sphere, Float(k) / 6))
        }
    }

    // MARK: Animation

    private func tick(_ dt: Float) {
        clock += dt
        let pulse = 1 + 0.08 * sin(clock * 4)
        for (e, base) in pulsing { e.scale = SIMD3(repeating: base * pulse) }
        guard path.count > 1 else { return }
        for (e, phase) in particles {
            let t = (clock * 0.45 + phase).truncatingRemainder(dividingBy: 1)
            let f = t * Float(path.count - 1)
            let i = min(Int(f), path.count - 2)
            let frac = f - Float(i)
            e.position = path[i] + (path[i + 1] - path[i]) * frac
            e.scale = SIMD3(repeating: 0.6 + 0.4 * sin(t * .pi))
        }
    }
}
