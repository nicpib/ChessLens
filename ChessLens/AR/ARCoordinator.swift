import ARKit
import AVFoundation
import RealityKit
import UIKit
import simd

/// Owns the ARView/ARSession. ARKit is the single camera pipeline: it gives world tracking for
/// the hologram and the raw frames for Vision/Core ML, so both always agree on geometry.
final class ARCoordinator: NSObject, ARSessionDelegate {
    let arView: ARView
    let processor: FrameProcessor
    private(set) lazy var hologram = HologramRenderer(arView: arView)

    private(set) var board: BoardGeometry?
    private var boardAnchor: ARAnchor?
    private var lastSubmit: TimeInterval = 0
    private var lastTimestamp: TimeInterval = 0
    var onFrameUpdate: (() -> Void)?
    var onTrackingMessage: ((String?) -> Void)?

    override init() {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView = view
        processor = FrameProcessor(session: view.session)
        super.init()
        arView.renderOptions.insert(.disableMotionBlur)
        arView.renderOptions.insert(.disableDepthOfField)
        arView.renderOptions.insert(.disableHDR)
        arView.environment.sceneUnderstanding.options = []
        arView.session.delegate = self
    }

    func startSession() {
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.isAutoFocusEnabled = true
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)   // LiDAR on iPhone 15 Pro: instant, precise surfaces
        }
        // Highest-resolution 4:3 format at ≥ 30 fps gives the classifier the most pixels per piece.
        if let format = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter({ $0.framesPerSecond >= 30 && $0.imageResolution.width <= 1920
                      && abs($0.imageResolution.width / $0.imageResolution.height - 4.0 / 3.0) < 0.01 })
            .max(by: { $0.imageResolution.width < $1.imageResolution.width }) {
            config.videoFormat = format
        }
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    func pause() { arView.session.pause() }

    // MARK: Board anchoring

    func setBoard(_ geometry: BoardGeometry, showOutline: Bool) {
        if let old = boardAnchor { arView.session.remove(anchor: old) }
        let anchor = ARAnchor(name: "chessboard", transform: geometry.anchorTransform)
        arView.session.add(anchor: anchor)
        boardAnchor = anchor
        board = geometry
        processor.setBoard(geometry)
        hologram.attach(to: anchor, board: geometry, showOutline: showOutline)
    }

    func clearBoard() {
        if let old = boardAnchor { arView.session.remove(anchor: old) }
        boardAnchor = nil
        board = nil
        processor.setBoard(nil)
        hologram.detach()
    }

    // MARK: Screen-space helpers (main thread)

    func screenPoint(_ world: SIMD3<Float>) -> CGPoint? { arView.project(world) }

    /// Intersects a screen touch with the board plane (or the nearest horizontal surface).
    func worldPoint(atScreen point: CGPoint, plane: BoardGeometry?) -> SIMD3<Float>? {
        if let plane, let ray = arView.ray(through: point), let hit = plane.intersect(rayOrigin: ray.origin, direction: ray.direction) {
            return hit
        }
        if let hit = arView.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first {
            let t = hit.worldTransform.columns.3
            return SIMD3(t.x, t.y, t.z)
        }
        return nil
    }

    /// Places a default-size board flat on the table at the centre of the screen, squared to the camera.
    func manualBoardCorners(sizeMeters: Float = 0.4) -> [SIMD3<Float>]? {
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        guard let c = worldPoint(atScreen: center, plane: nil), let frame = arView.session.currentFrame else { return nil }
        let cam = frame.camera.transform.columns.3
        var toCam = SIMD3(cam.x, c.y, cam.z) - c
        if simd_length(toCam) < 1e-3 { toCam = [0, 0, 1] }
        let back = simd_normalize(toCam)           // toward the player
        let right = simd_normalize(simd_cross([0, 1, 0], back))
        let h = sizeMeters / 2
        let a1 = c + back * h - right * h, h1 = c + back * h + right * h
        let h8 = c - back * h + right * h, a8 = c - back * h - right * h
        return [a1, h1, h8, a8]
    }

    // MARK: Torch

    func setTorch(_ on: Bool) -> Bool {
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera ?? AVCaptureDevice.default(for: .video),
              device.hasTorch else { return false }
        do {
            try device.lockForConfiguration()
            if on { try device.setTorchModeOn(level: 0.6) } else { device.torchMode = .off }
            device.unlockForConfiguration()
            return true
        } catch {
            return false
        }
    }

    // MARK: ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        onFrameUpdate?()
        guard frame.timestamp - lastSubmit >= 1.0 / 12.0, !processor.isBusy else { return }
        switch frame.camera.trackingState {
        case .normal: break
        default: return
        }
        lastSubmit = frame.timestamp
        let anchorTransform = boardAnchor.flatMap { a in frame.anchors.first { $0.identifier == a.identifier }?.transform }
        let input = FrameInput(
            pixelBuffer: frame.capturedImage,
            camera: CameraSnapshot(transform: frame.camera.transform, intrinsics: frame.camera.intrinsics,
                                   imageResolution: frame.camera.imageResolution),
            boardAnchorTransform: anchorTransform,
            timestamp: frame.timestamp)
        if let t = anchorTransform { board?.anchorTransform = t }
        processor.submit(input)
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let message: String?
        switch camera.trackingState {
        case .normal: message = nil
        case .notAvailable: message = "AR tracking unavailable"
        case .limited(let reason):
            switch reason {
            case .initializing: message = "Move the phone slowly to start tracking"
            case .excessiveMotion: message = "Slow down — moving too fast"
            case .insufficientFeatures: message = "Not enough detail — add light"
            case .relocalizing: message = "Relocalizing…"
            @unknown default: message = "Tracking limited"
            }
        }
        DispatchQueue.main.async { self.onTrackingMessage?(message) }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        DispatchQueue.main.async { self.onTrackingMessage?("Camera interrupted") }
    }
}
