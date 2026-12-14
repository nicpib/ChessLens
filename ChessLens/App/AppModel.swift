import ARKit
import AVFoundation
import Combine
import Foundation
import SwiftUI
import simd

struct Suggestion: Identifiable, Hashable {
    let id: Int
    let description: MoveDescription
    let evalText: String
    let depth: Int
}

struct Banner: Identifiable, Equatable {
    enum Kind { case info, warning, success }
    let id = UUID()
    let kind: Kind
    let text: String
}

/// Central coordinator: wires camera/vision, the chess state, Stockfish, voice and the hologram.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case needsPermission, permissionDenied, searching, adjusting, tracking }

    // Published UI state
    @Published var phase: Phase = .needsPermission
    @Published private(set) var position = Position.start
    @Published private(set) var moveLog: [String] = []
    @Published private(set) var analysis: EngineAnalysis?
    @Published private(set) var suggestions: [Suggestion] = []
    @Published private(set) var engineState: StockfishEngine.State = .notStarted
    @Published private(set) var trackingStatus = TrackingStatus()
    @Published private(set) var trackingMessage: String?
    @Published var banner: Banner?
    @Published var ambiguousMoves: [MoveDescription] = []
    @Published var unexplainedChange = false
    @Published private(set) var lastDetectedMove: String?
    @Published private(set) var screenCorners: [CGPoint] = []
    @Published var showEditor = false
    @Published var showSettings = false
    @Published var showMovePicker = false
    @Published var editorSeed: Position?
    @Published var torchOn = false
    @Published private(set) var scanning = false
    @Published private(set) var datasetCount = 0
    @Published private(set) var searchHint: String?

    let settings = AppSettings()
    let ar = ARCoordinator()
    let engine = StockfishEngine()
    let announcer = MoveAnnouncer()

    private var history: [Position] = []
    private var candidateCorners: [SIMD3<Float>]?
    private var candidateStreak = 0
    private var adjustCorners: [SIMD3<Float>] = []
    private var announcedFEN: String?
    private var shownHint: Move?
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    var classifierAvailable: Bool { ar.processor.classifierAvailable }
    var best: Suggestion? { suggestions.first }
    var isAssistTurn: Bool { settings.assistSide.includes(position.sideToMove) }

    init() {
        settings.objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.applySettings() } }
            .store(in: &cancellables)
    }

    // MARK: Startup & permissions

    func onAppear() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: start()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted { self.start() } else { self.phase = .permissionDenied }
                }
            }
        default: phase = .permissionDenied
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        let p = ar.processor
        // All of these callbacks are delivered on the main queue.
        p.onCandidateBoard = { [weak self] c in MainActor.assumeIsolated { self?.handleCandidate(c) } }
        p.onSearchHint = { [weak self] h in MainActor.assumeIsolated { self?.searchHint = h } }
        p.onStatus = { [weak self] s in MainActor.assumeIsolated { self?.trackingStatus = s } }
        p.onDetection = { [weak self] r, basedOn in MainActor.assumeIsolated { self?.handleDetection(r, basedOn: basedOn) } }
        ar.onFrameUpdate = { [weak self] in MainActor.assumeIsolated { self?.updateScreenCorners() } }
        ar.onTrackingMessage = { [weak self] m in MainActor.assumeIsolated { self?.trackingMessage = m } }
        engine.onAnalysis = { [weak self] a in MainActor.assumeIsolated { self?.handleAnalysis(a) } }
        engine.onStateChange = { [weak self] s in
            MainActor.assumeIsolated {
                self?.engineState = s
                if case .failed(let msg) = s { self?.banner = Banner(kind: .warning, text: msg) }
            }
        }
        applySettings()
        ar.startSession()
        engine.start(config: settings.engineConfig)
        beginSearching()
        analyze()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        guard started else { return }
        switch phase {
        case .active:
            ar.arView.session.run(ar.arView.session.configuration ?? {
                let c = ARWorldTrackingConfiguration(); c.planeDetection = [.horizontal]; return c
            }())
            analyze()
        case .background:
            engine.stop()
            ar.pause()
        default: break
        }
    }

    private func applySettings() {
        announcer.isMuted = !settings.voiceEnabled
        announcer.rate = Float(settings.speechRate)
        announcer.voiceIdentifier = settings.voiceIdentifier.isEmpty ? nil : settings.voiceIdentifier
        ar.processor.setSensitivity(Float(settings.sensitivity))
        ar.processor.setRecording(settings.recordTrainingData)
        ar.hologram.setOutlineVisible(settings.showBoardOutline)
        engine.updateConfig(settings.engineConfig)
        refreshHologram()
    }

    // MARK: Board finding

    func beginSearching() {
        ar.clearBoard()
        candidateCorners = nil
        candidateStreak = 0
        searchHint = nil
        screenCorners = []
        shownHint = nil
        phase = .searching
        ar.processor.setMode(.searching)
    }

    private func handleCandidate(_ corners: [SIMD3<Float>]) {
        guard phase == .searching else { return }
        if let prev = candidateCorners, zip(prev, corners).allSatisfy({ simd_distance($0, $1) < 0.025 }) {
            candidateStreak += 1
        } else {
            candidateStreak = 0
        }
        candidateCorners = corners
        if settings.autoLockBoard && candidateStreak >= 4 { lockDetectedBoard() }
    }

    var hasCandidate: Bool { candidateCorners != nil }

    func lockDetectedBoard() {
        guard let c = candidateCorners else { return }
        calibrate(corners: c)
    }

    /// No outline found (e.g. a borderless board): drop a default board and let the user drag corners.
    func placeBoardManually() {
        guard let corners = ar.manualBoardCorners() else {
            banner = Banner(kind: .warning, text: "Point the camera at the table first so the surface can be found.")
            return
        }
        ar.processor.setMode(.idle)
        adjustCorners = corners
        phase = .adjusting
    }

    private func calibrate(corners: [SIMD3<Float>]) {
        ar.processor.setMode(.idle)
        let fresh = history.isEmpty && position == .start
        ar.processor.calibrate(worldCorners: corners, assumeStartPosition: fresh) { [weak self] geometry, found, darkOK in
            MainActor.assumeIsolated { self?.finishCalibration(geometry, found: found, darkOK: darkOK, fresh: fresh) }
        }
    }

    private func finishCalibration(_ geometry: BoardGeometry, found: Bool, darkOK: Bool, fresh: Bool) {
        do {
            ar.setBoard(geometry, showOutline: settings.showBoardOutline)
            enterTracking()
            if fresh && !found {
                banner = Banner(kind: .info, text: "Board locked. Couldn't see a starting setup, so White is assumed nearest you — tap Rotate if not.")
            } else if !darkOK {
                banner = Banner(kind: .warning, text: "a1 looks light. Check the board is set up with a dark square at White's bottom-left, or tap Rotate.")
            } else {
                banner = Banner(kind: .success, text: "Board locked. White is on ranks 1–2.")
            }
        }
    }

    private func enterTracking() {
        phase = .tracking
        screenCorners = []
        ar.processor.setPosition(position, resetReference: true)
        ar.processor.setMode(.tracking)
        shownHint = nil
        refreshHologram()
        analyze()
    }

    func startAdjusting() {
        guard let b = ar.board else { return }
        ar.processor.setMode(.idle)
        adjustCorners = b.worldCorners
        phase = .adjusting
    }

    func dragCorner(_ index: Int, to screen: CGPoint) {
        guard adjustCorners.indices.contains(index),
              let w = ar.worldPoint(atScreen: screen, plane: ar.board ?? BoardGeometry(worldCorners: adjustCorners)) else { return }
        adjustCorners[index] = w
        updateScreenCorners()
    }

    func finishAdjusting() {
        guard adjustCorners.count == 4 else { return }
        let ordered = BoardGeometry.orderedCounterClockwise(adjustCorners)
        ar.setBoard(BoardGeometry(worldCorners: ordered), showOutline: settings.showBoardOutline)
        enterTracking()
    }

    func rotateBoard() {
        guard let b = ar.board else { return }
        ar.setBoard(b.rotated(quarterTurns: 1), showOutline: settings.showBoardOutline)
        enterTracking()
        banner = Banner(kind: .info, text: "Board rotated 90°. White should be on the glowing near edge.")
    }

    private func updateScreenCorners() {
        switch phase {
        case .searching:
            screenCorners = candidateCorners?.compactMap { ar.screenPoint($0) } ?? []
        case .adjusting:
            screenCorners = adjustCorners.compactMap { ar.screenPoint($0) }
        default:
            if !screenCorners.isEmpty { screenCorners = [] }
        }
    }

    // MARK: Moves from the camera

    private func handleDetection(_ result: MoveDetector.Result, basedOn: Position) {
        guard phase == .tracking else { return }
        guard basedOn == position else {
            ar.processor.setPosition(position, resetReference: false)
            return
        }
        switch result {
        case .noChange:
            ar.processor.setPosition(position, resetReference: false)
        case .move(let m):
            apply(m, source: "Detected")
        case .twoMoves(let a, let b):
            apply(a, source: "Detected", reanalyze: false)
            apply(b, source: "Detected")
        case .ambiguous(let moves):
            ambiguousMoves = moves.compactMap { MoveDescription(move: $0, in: position) }
            if ambiguousMoves.isEmpty { unexplainedChange = true }
        case .unexplained:
            unexplainedChange = true
        }
    }

    /// Plays a legal move on the internal board (from the camera, a picker, or the user).
    func apply(_ move: Move, source: String = "", reanalyze: Bool = true) {
        guard let desc = MoveDescription(move: move, in: position), let next = position.playing(move) else { return }
        history.append(position)
        moveLog.append(desc.san)
        position = next
        lastDetectedMove = "\(source.isEmpty ? "" : source + ": ")\(desc.san)"
        ambiguousMoves = []
        unexplainedChange = false
        ar.processor.setPosition(next, resetReference: true)
        if let outcome = next.outcome {
            switch outcome {
            case .checkmate(let w): announcer.announce("Checkmate. \(w.name) wins."); banner = Banner(kind: .success, text: "Checkmate — \(w.name) wins")
            case .stalemate: announcer.announce("Stalemate."); banner = Banner(kind: .info, text: "Stalemate")
            }
        }
        if reanalyze { analyze() }
    }

    func chooseAmbiguous(_ d: MoveDescription) { apply(d.move, source: "Confirmed") }

    func dismissChange() {
        ambiguousMoves = []
        unexplainedChange = false
        ar.processor.acceptCurrentImageAsReference()
    }

    /// Takes back the last move (e.g. a misread) and lets the user pick the right one.
    func undoLastMove(pickCorrection: Bool) {
        guard let prev = history.popLast() else { return }
        position = prev
        if !moveLog.isEmpty { moveLog.removeLast() }
        lastDetectedMove = nil
        ar.processor.setPosition(prev, resetReference: !pickCorrection)
        analyze()
        if pickCorrection { showMovePicker = true }
    }

    func pickedFromList(_ m: Move) {
        showMovePicker = false
        apply(m, source: "Entered")
    }

    // MARK: Whole-board recognition & editing

    func scanBoard() {
        guard phase == .tracking else { return }
        scanning = true
        ar.processor.scanPosition(sideToMove: position.sideToMove) { [weak self] result in
            MainActor.assumeIsolated { self?.finishScan(result) }
        }
    }

    private func finishScan(_ result: Result<Position, Error>) {
        scanning = false
        switch result {
        case .success(let p):
            editorSeed = p
            showEditor = true
        case .failure(let e):
            banner = Banner(kind: .warning, text: e.localizedDescription)
        }
    }

    func openEditor() {
        editorSeed = position
        showEditor = true
    }

    func commitEdited(_ p: Position) {
        history.removeAll()
        moveLog.removeAll()
        position = p
        ambiguousMoves = []
        unexplainedChange = false
        ar.processor.setPosition(p, resetReference: true)
        lastDetectedMove = nil
        analyze()
    }

    func newGame() { commitEdited(.start) }

    // MARK: Engine

    private func analyze() {
        suggestions = []
        analysis = nil
        announcedFEN = nil
        refreshHologram()
        guard position.outcome == nil else { engine.stop(); return }
        engine.analyze(position)
    }

    private func handleAnalysis(_ a: EngineAnalysis) {
        guard a.fen == position.fen else { return }  // stale
        analysis = a
        // Every suggestion is checked against our own legal move generator before use.
        suggestions = a.lines.compactMap { line in
            guard let uci = line.pv.first, let m = position.legalMove(fromUCI: uci),
                  let d = MoveDescription(move: m, in: position) else { return nil }
            let sign = position.sideToMove == .white ? 1 : -1
            let eval: String
            if let mate = line.mate { eval = mate * sign > 0 ? "M\(abs(mate))" : "-M\(abs(mate))" }
            else { eval = String(format: "%+.2f", Double((line.centipawns ?? 0) * sign) / 100) }
            return Suggestion(id: line.multipv, description: d, evalText: eval, depth: line.depth)
        }
        refreshHologram()

        guard let best, isAssistTurn, phase == .tracking, announcedFEN != a.fen else { return }
        let target = settings.maxDepth > 0 ? min(settings.announceDepth, settings.maxDepth) : settings.announceDepth
        if a.depth >= target || (a.lines.first?.mate != nil && a.depth >= 8) {
            announcedFEN = a.fen
            announcer.announce(best.description.spokenText)
        }
    }

    private func refreshHologram() {
        let show = settings.hologramEnabled && phase == .tracking && isAssistTurn
        guard show, let b = ar.board, let best, best.depth >= 8 else {
            if shownHint != nil { ar.hologram.clearHint(); shownHint = nil }
            return
        }
        guard shownHint != best.description.move else { return }
        shownHint = best.description.move
        ar.hologram.showHint(move: best.description.move, isCapture: best.description.captured != nil, board: b)
    }

    func replayVoice() {
        if let best, announcer.lastText == nil { announcer.announce(best.description.spokenText) }
        else { announcer.replay() }
    }

    func toggleTorch() {
        let target = !torchOn
        if ar.setTorch(target) { torchOn = target }
        else { banner = Banner(kind: .warning, text: "The flashlight isn't available right now.") }
    }

    func refreshDatasetCount() {
        ar.processor.datasetCount { [weak self] n in MainActor.assumeIsolated { self?.datasetCount = n } }
    }
    var datasetURL: URL { ar.processor.datasetURL }
}
