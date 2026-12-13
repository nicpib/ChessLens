import Foundation

/// One principal variation reported by Stockfish.
struct EngineLine: Identifiable, Hashable {
    var id: Int { multipv }
    let multipv: Int
    let depth: Int
    /// Centipawns from the side to move's point of view (nil if a mate score).
    let centipawns: Int?
    /// Mate in N from the side to move's point of view (negative = getting mated).
    let mate: Int?
    let pv: [String]
}

struct EngineAnalysis: Equatable {
    let fen: String
    let sideToMove: PieceColor
    var lines: [EngineLine]
    var depth: Int { lines.first?.depth ?? 0 }

    /// Evaluation in pawns from White's point of view, clamped for display.
    var whiteEvalPawns: Double? {
        guard let best = lines.first else { return nil }
        let sign: Double = sideToMove == .white ? 1 : -1
        if let m = best.mate { return m > 0 ? 100 * sign : -100 * sign }
        if let cp = best.centipawns { return Double(cp) / 100 * sign }
        return nil
    }

    var whiteEvalText: String {
        guard let best = lines.first else { return "–" }
        let sign = sideToMove == .white ? 1 : -1
        if let m = best.mate { return m * sign > 0 ? "M\(abs(m))" : "-M\(abs(m))" }
        if let cp = best.centipawns { return String(format: "%+.2f", Double(cp * sign) / 100) }
        return "–"
    }
}

struct EngineConfig: Equatable {
    var threads: Int = 4          // A17 Pro: 2 performance + 4 efficiency cores
    var hashMB: Int = 128
    var multiPV: Int = 3
    var maxDepth: Int = 0         // 0 = unlimited (analyse until the position changes)
}

/// Swift UCI client for the embedded Stockfish engine.
/// Handles the stop → bestmove → new search handshake so stale output is never shown.
final class StockfishEngine {
    enum State: Equatable { case notStarted, starting, ready, failed(String) }

    var onAnalysis: ((EngineAnalysis) -> Void)?
    var onStateChange: ((State) -> Void)?

    private let bridge = StockfishBridge.shared
    private let queue = DispatchQueue(label: "chesslens.engine")
    private(set) var state: State = .notStarted { didSet { let s = state; DispatchQueue.main.async { self.onStateChange?(s) } } }

    private var config = EngineConfig()
    private var searching = false
    private var stopping = false
    private var pending: Position?
    private var current: Position?
    private var lines: [Int: EngineLine] = [:]
    private var lastPublish = Date.distantPast
    private var handshakeWaiters: [String: [() -> Void]] = [:]

    // MARK: Lifecycle

    func start(config: EngineConfig) {
        queue.async {
            guard self.state == .notStarted else { return }
            self.config = config
            guard let nets = Self.locateNetworks() else {
                self.state = .failed("Stockfish NNUE network files are missing from the app bundle. Run scripts/fetch_stockfish.sh and rebuild.")
                return
            }
            self.state = .starting
            self.bridge.start { [weak self] line in self?.queue.async { self?.handle(line: line) } }
            self.waitFor("uciok") {
                self.send("setoption name EvalFile value \(nets.big)")
                self.send("setoption name EvalFileSmall value \(nets.small)")
                self.applyOptions()
                self.waitFor("readyok") {
                    self.state = .ready
                    if let p = self.pending { self.pending = nil; self.beginSearch(p) }
                }
                self.send("isready")
            }
            self.send("uci")
        }
    }

    func updateConfig(_ newConfig: EngineConfig) {
        queue.async {
            guard newConfig != self.config else { return }
            self.config = newConfig
            guard self.state == .ready else { return }
            let resume = self.current
            if self.searching { self.pending = resume; self.requestStop() }
            self.applyOptions()
            if !self.searching, let r = resume { self.beginSearch(r) }
        }
    }

    /// Starts (or restarts) infinite analysis of `position`.
    func analyze(_ position: Position) {
        queue.async {
            guard self.state == .ready else { self.pending = position; return }
            if self.searching {
                self.pending = position
                self.requestStop()
            } else {
                self.beginSearch(position)
            }
        }
    }

    func stop() {
        queue.async {
            self.pending = nil
            if self.searching { self.requestStop() }
        }
    }

    // MARK: Internals

    private func applyOptions() {
        send("setoption name Threads value \(config.threads)")
        send("setoption name Hash value \(config.hashMB)")
        send("setoption name MultiPV value \(config.multiPV)")
    }

    private func beginSearch(_ position: Position) {
        current = position
        lines = [:]
        searching = true
        stopping = false
        send("position fen \(position.fen)")
        send(config.maxDepth > 0 ? "go depth \(config.maxDepth)" : "go infinite")
    }

    private func requestStop() {
        guard !stopping else { return }
        stopping = true
        send("stop")
    }

    private func send(_ cmd: String) { bridge.sendCommand(cmd) }

    private func waitFor(_ token: String, _ action: @escaping () -> Void) {
        handshakeWaiters[token, default: []].append(action)
    }

    private func handle(line: String) {
        if let waiters = handshakeWaiters[line], !waiters.isEmpty {
            handshakeWaiters[line] = nil
            waiters.forEach { $0() }
            return
        }
        if line.hasPrefix("bestmove") {
            searching = false
            stopping = false
            publish(force: true)
            if let next = pending {
                pending = nil
                beginSearch(next)
            }
            return
        }
        if line.hasPrefix("info "), !stopping, let parsed = Self.parseInfo(line) {
            lines[parsed.multipv] = parsed
            publish(force: false)
        }
    }

    private func publish(force: Bool) {
        guard let pos = current, !lines.isEmpty, !stopping || force else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.12 else { return }
        lastPublish = now
        let sorted = lines.values.sorted { $0.multipv < $1.multipv }
        let analysis = EngineAnalysis(fen: pos.fen, sideToMove: pos.sideToMove, lines: sorted)
        DispatchQueue.main.async { self.onAnalysis?(analysis) }
    }

    static func parseInfo(_ line: String) -> EngineLine? {
        let t = line.split(separator: " ").map(String.init)
        guard t.contains("pv"), !t.contains("lowerbound"), !t.contains("upperbound") else { return nil }
        var depth = 0, multipv = 1
        var cp: Int?, mate: Int?
        var pv: [String] = []
        var i = 1
        while i < t.count {
            switch t[i] {
            case "depth": depth = Int(t[safe: i + 1] ?? "") ?? 0; i += 2
            case "multipv": multipv = Int(t[safe: i + 1] ?? "") ?? 1; i += 2
            case "score":
                if t[safe: i + 1] == "cp" { cp = Int(t[safe: i + 2] ?? "") }
                if t[safe: i + 1] == "mate" { mate = Int(t[safe: i + 2] ?? "") }
                i += 3
            case "pv":
                pv = Array(t[(i + 1)...])
                i = t.count
            default: i += 1
            }
        }
        guard !pv.isEmpty, cp != nil || mate != nil else { return nil }
        return EngineLine(multipv: multipv, depth: depth, centipawns: cp, mate: mate, pv: pv)
    }

    /// Finds the two NNUE networks shipped in the bundle (big ≈ 100+ MB, small ≈ 3–6 MB).
    static func locateNetworks() -> (big: String, small: String)? {
        var paths = Bundle.main.paths(forResourcesOfType: "nnue", inDirectory: nil)
        paths += Bundle.main.paths(forResourcesOfType: "nnue", inDirectory: "NNUE")
        let sized = Set(paths).compactMap { p -> (String, Int)? in
            guard let size = (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int else { return nil }
            return (p, size)
        }.sorted { $0.1 > $1.1 }
        guard sized.count >= 2 else { return nil }
        return (sized[0].0, sized[sized.count - 1].0)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
