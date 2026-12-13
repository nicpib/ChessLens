import ARKit
import CoreVideo
import Foundation
import Vision
import simd

struct FrameInput {
    let pixelBuffer: CVPixelBuffer
    let camera: CameraSnapshot
    let boardAnchorTransform: simd_float4x4?
    let timestamp: TimeInterval
}

struct TrackingStatus: Equatable {
    var boardVisible = false
    var handPresent = false
    var stable = false
}

/// The real-time vision pipeline. Runs on its own serial queue at ~12 Hz:
/// board search → anchored board warping → hand/motion gating → change detection → move inference.
final class FrameProcessor {
    enum Mode { case idle, searching, tracking }

    // Callbacks are delivered on the main queue.
    var onCandidateBoard: (([SIMD3<Float>]) -> Void)?
    var onStatus: ((TrackingStatus) -> Void)?
    var onDetection: ((MoveDetector.Result, Position) -> Void)?

    let queue = DispatchQueue(label: "chesslens.vision", qos: .userInitiated)
    private let imager = BoardImager()
    private lazy var detector = BoardDetector(imager: imager)
    private let classifier = PieceClassifier()
    private let recorder = TrainingDataRecorder()
    private weak var session: ARSession?

    // State (queue-confined)
    private var mode: Mode = .idle
    private var board: BoardGeometry?
    private var position = Position.start
    private var moveDetector = MoveDetector()
    private var lastInput: FrameInput?
    private var previous: SquareDescriptors?
    private var latest: SquareDescriptors?
    private var reference: SquareDescriptors?
    private var stableFrames = 0
    private var awaitingResolution = false
    private var frameCounter = 0
    private var status = TrackingStatus()
    private var recordTrainingData = false
    private var pendingRecording = false

    private let busyLock = NSLock()
    private var _busy = false
    var isBusy: Bool { busyLock.lock(); defer { busyLock.unlock() }; return _busy }
    private func setBusy(_ b: Bool) { busyLock.lock(); _busy = b; busyLock.unlock() }

    var classifierAvailable: Bool { classifier.isAvailable }
    var datasetURL: URL { recorder.root }

    init(session: ARSession) { self.session = session }

    // MARK: Control (call from any thread)

    func setMode(_ m: Mode) { queue.async { self.mode = m; self.resetStability() } }

    func setBoard(_ b: BoardGeometry?) {
        queue.async {
            self.board = b
            self.reference = nil
            self.awaitingResolution = false
            self.resetStability()
        }
    }

    /// Updates the known position. `resetReference` = the current board image now represents it.
    func setPosition(_ p: Position, resetReference: Bool) {
        queue.async {
            self.position = p
            self.awaitingResolution = false
            if resetReference {
                self.reference = nil      // re-captured at the next stable frame
                self.pendingRecording = self.recordTrainingData
            }
        }
    }

    func setSensitivity(_ s: Float) { queue.async { self.moveDetector.sensitivity = s } }
    func setRecording(_ on: Bool) { queue.async { self.recordTrainingData = on } }
    func datasetCount(_ done: @escaping (Int) -> Void) {
        queue.async { let n = self.recorder.sampleCount(); DispatchQueue.main.async { done(n) } }
    }

    /// Main entry point: process one frame (frames are dropped while busy).
    func submit(_ input: FrameInput) {
        guard !isBusy else { return }
        setBusy(true)
        queue.async {
            defer { self.setBusy(false) }
            self.lastInput = input
            if let t = input.boardAnchorTransform { self.board?.anchorTransform = t }
            switch self.mode {
            case .idle: break
            case .searching: self.search(input)
            case .tracking: self.track(input)
            }
        }
    }

    // MARK: Calibration

    /// Refines user/auto corners against the latest frame and determines where White sits.
    func calibrate(worldCorners: [SIMD3<Float>], assumeStartPosition: Bool,
                   completion: @escaping (BoardGeometry, _ orientationFound: Bool, _ darkSquareOK: Bool) -> Void) {
        queue.async {
            var geometry = BoardGeometry(worldCorners: worldCorners)
            var found = false
            var darkOK = true
            if let input = self.lastInput {
                geometry = self.detector.refine(geometry, pixelBuffer: input.pixelBuffer, camera: input.camera)
                if assumeStartPosition,
                   let quad = geometry.imageQuad(camera: input.camera),
                   let img = self.imager.boardImage(from: input.pixelBuffer, quad: quad) {
                    let d = SquareDescriptors(image: img)
                    if let k = OrientationDetector.quarterTurnsForWhite(d) {
                        found = true
                        geometry = geometry.rotated(quarterTurns: k)
                        if let q2 = geometry.imageQuad(camera: input.camera),
                           let img2 = self.imager.boardImage(from: input.pixelBuffer, quad: q2) {
                            darkOK = OrientationDetector.darkSquareCheckPasses(SquareDescriptors(image: img2))
                        }
                    }
                }
            }
            DispatchQueue.main.async { completion(geometry, found, darkOK) }
        }
    }

    // MARK: Recognition from scratch (Core ML)

    func scanPosition(sideToMove: PieceColor, completion: @escaping (Result<Position, Error>) -> Void) {
        queue.async {
            let result: Result<Position, Error>
            if !self.classifier.isAvailable {
                result = .failure(ScanError.noModel)
            } else if let input = self.lastInput, let board = self.board,
                      board.imageQuad(camera: input.camera) != nil {
                var probs: [[String: Float]] = []
                for sq in Square.all {
                    if let crop = self.imager.pieceCrop(pixelBuffer: input.pixelBuffer, board: board, square: sq, camera: input.camera) {
                        probs.append(self.classifier.classify(crop))
                    } else {
                        probs.append(["empty": 1])
                    }
                }
                result = .success(PieceClassifier.assemble(probs, sideToMove: sideToMove))
            } else {
                result = .failure(ScanError.boardNotVisible)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    enum ScanError: LocalizedError {
        case noModel, boardNotVisible
        var errorDescription: String? {
            switch self {
            case .noModel: return "No piece-recognition model is installed yet. Track a game from the start position with dataset recording on, train the model (see README), then add ChessPieceClassifier.mlmodel to the project."
            case .boardNotVisible: return "Keep the whole board in view to scan it."
            }
        }
    }

    // MARK: Searching

    private func search(_ input: FrameInput) {
        frameCounter += 1
        guard frameCounter % 3 == 0, let session else { return }
        guard let rect = detector.detectRectangle(in: input.pixelBuffer, imageSize: input.camera.imageResolution),
              let world = detector.liftToWorld(rect, camera: input.camera, session: session) else { return }
        let labelled = detector.initialLabeling(world, cameraPosition: input.camera.position)
        // Reject implausible sizes (real boards: 25–70 cm playing area).
        let side = simd_distance(labelled[0], labelled[1])
        guard side > 0.18, side < 0.8 else { return }
        DispatchQueue.main.async { self.onCandidateBoard?(labelled) }
    }

    // MARK: Tracking

    private func resetStability() {
        stableFrames = 0
        previous = nil
    }

    private func publish(_ s: TrackingStatus) {
        guard s != status else { return }
        status = s
        DispatchQueue.main.async { self.onStatus?(s) }
    }

    private func handOverBoard(_ input: FrameInput, quad: [CGPoint]) -> Bool {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        let handler = VNImageRequestHandler(cvPixelBuffer: input.pixelBuffer, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil, let hands = request.results, !hands.isEmpty else { return false }
        let size = input.camera.imageResolution
        // Grow the board area a little: hands hovering at the edge still occlude pieces.
        let center = CGPoint(x: quad.map(\.x).reduce(0, +) / 4, y: quad.map(\.y).reduce(0, +) / 4)
        let grown = CGMutablePath()
        grown.addLines(between: quad.map { CGPoint(x: center.x + ($0.x - center.x) * 1.15, y: center.y + ($0.y - center.y) * 1.15) })
        grown.closeSubpath()
        for hand in hands {
            guard let points = try? hand.recognizedPoints(.all) else { continue }
            for (_, p) in points where p.confidence > 0.3 {
                let px = CGPoint(x: p.location.x * size.width, y: (1 - p.location.y) * size.height)
                if grown.contains(px) { return true }
            }
        }
        return false
    }

    private func track(_ input: FrameInput) {
        guard let board else { return }
        guard let quad = board.imageQuad(camera: input.camera),
              let image = imager.boardImage(from: input.pixelBuffer, quad: quad) else {
            resetStability()
            publish(TrackingStatus(boardVisible: false, handPresent: false, stable: false))
            return
        }
        let hand = handOverBoard(input, quad: quad)
        let desc = SquareDescriptors(image: image)
        defer { previous = desc }

        let motion: Float = previous.map { desc.change(from: $0).sorted()[56] } ?? 1  // 88th percentile
        if hand || motion > 0.22 { stableFrames = 0 } else { stableFrames += 1 }
        let stable = stableFrames >= 5
        publish(TrackingStatus(boardVisible: true, handPresent: hand, stable: stable))
        guard stable else { return }
        latest = desc

        guard let ref = reference else {
            reference = desc
            if pendingRecording {
                pendingRecording = false
                recordCrops(input: input, board: board)
            }
            return
        }
        guard !awaitingResolution else { return }

        let change = desc.change(from: ref)
        let result = moveDetector.detect(change: change, position: position, away: board.awayFromCamera(camera: input.camera))
        switch result {
        case .noChange:
            // Follow slow lighting drift so it never accumulates into a false move.
            if (change.max() ?? 0) < 0.12 { reference = desc }
        default:
            awaitingResolution = true
            let basedOn = position
            DispatchQueue.main.async { self.onDetection?(result, basedOn) }
        }
    }

    private func recordCrops(input: FrameInput, board: BoardGeometry) {
        var crops: [(Square, CGImage)] = []
        for sq in Square.all {
            if let c = imager.pieceCrop(pixelBuffer: input.pixelBuffer, board: board, square: sq, camera: input.camera) {
                crops.append((sq, c))
            }
        }
        recorder.save(crops: crops, position: position)
    }

    /// The user dismissed an unexplained change: accept the current image as the reference.
    func acceptCurrentImageAsReference() {
        queue.async {
            self.reference = self.latest
            self.awaitingResolution = false
        }
    }
}
