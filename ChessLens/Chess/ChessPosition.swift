import Foundation

/// A complete chess position with full legal move generation.
/// Used to (1) constrain camera move detection to legal moves, (2) validate every
/// engine suggestion before it is shown/spoken, (3) produce SAN and speech text.
struct Position: Hashable, Codable {
    var board: [Piece?]
    var sideToMove: PieceColor
    var castling: CastlingRights
    var enPassant: Square?
    var halfmoveClock: Int
    var fullmoveNumber: Int

    static let startFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    static let start = Position(fen: startFEN)!

    static var empty: Position {
        Position(board: Array(repeating: nil, count: 64), sideToMove: .white, castling: [],
                 enPassant: nil, halfmoveClock: 0, fullmoveNumber: 1)
    }

    init(board: [Piece?], sideToMove: PieceColor, castling: CastlingRights,
         enPassant: Square?, halfmoveClock: Int, fullmoveNumber: Int) {
        self.board = board
        self.sideToMove = sideToMove
        self.castling = castling
        self.enPassant = enPassant
        self.halfmoveClock = halfmoveClock
        self.fullmoveNumber = fullmoveNumber
    }

    subscript(_ sq: Square) -> Piece? {
        get { board[sq.index] }
        set { board[sq.index] = newValue }
    }

    // MARK: FEN

    init?(fen: String) {
        let parts = fen.split(separator: " ").map(String.init)
        guard parts.count >= 1 else { return nil }
        var board = [Piece?](repeating: nil, count: 64)
        let rows = parts[0].split(separator: "/")
        guard rows.count == 8 else { return nil }
        for (i, row) in rows.enumerated() {
            let rank = 7 - i
            var file = 0
            for ch in row {
                if let d = ch.wholeNumberValue {
                    file += d
                } else if let p = Piece(fenChar: ch) {
                    guard file < 8 else { return nil }
                    board[rank * 8 + file] = p
                    file += 1
                } else {
                    return nil
                }
            }
            guard file == 8 else { return nil }
        }
        self.board = board
        self.sideToMove = (parts.count > 1 && parts[1] == "b") ? .black : .white
        var rights: CastlingRights = []
        if parts.count > 2 {
            for ch in parts[2] {
                switch ch {
                case "K": rights.insert(.whiteKing)
                case "Q": rights.insert(.whiteQueen)
                case "k": rights.insert(.blackKing)
                case "q": rights.insert(.blackQueen)
                default: break
                }
            }
        }
        self.castling = rights
        self.enPassant = parts.count > 3 ? Square(name: parts[3]) : nil
        self.halfmoveClock = parts.count > 4 ? Int(parts[4]) ?? 0 : 0
        self.fullmoveNumber = parts.count > 5 ? Int(parts[5]) ?? 1 : 1
        sanitizeCastling()
    }

    var fen: String {
        var rows: [String] = []
        for rank in stride(from: 7, through: 0, by: -1) {
            var row = ""
            var empty = 0
            for file in 0..<8 {
                if let p = board[rank * 8 + file] {
                    if empty > 0 { row += "\(empty)"; empty = 0 }
                    row.append(p.fenChar)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { row += "\(empty)" }
            rows.append(row)
        }
        var c = ""
        if castling.contains(.whiteKing) { c += "K" }
        if castling.contains(.whiteQueen) { c += "Q" }
        if castling.contains(.blackKing) { c += "k" }
        if castling.contains(.blackQueen) { c += "q" }
        if c.isEmpty { c = "-" }
        // Only publish an e.p. square if an e.p. capture is actually legal (keeps FEN canonical).
        var ep = "-"
        if let e = enPassant, legalMoves().contains(where: { $0.to == e && self[$0.from]?.kind == .pawn }) {
            ep = e.name
        }
        return "\(rows.joined(separator: "/")) \(sideToMove == .white ? "w" : "b") \(c) \(ep) \(halfmoveClock) \(fullmoveNumber)"
    }

    /// Placement-only key, used to compare boards independent of counters.
    var placementKey: String { String(fen.split(separator: " ").first ?? "") }

    /// Drops castling rights that are impossible given the piece placement.
    mutating func sanitizeCastling() {
        let wk = Piece(.white, .king), bk = Piece(.black, .king)
        let wr = Piece(.white, .rook), br = Piece(.black, .rook)
        if board[4] != wk { castling.remove([.whiteKing, .whiteQueen]) }
        if board[7] != wr { castling.remove(.whiteKing) }
        if board[0] != wr { castling.remove(.whiteQueen) }
        if board[60] != bk { castling.remove([.blackKing, .blackQueen]) }
        if board[63] != br { castling.remove(.blackKing) }
        if board[56] != br { castling.remove(.blackQueen) }
    }

    /// Sets castling rights to every right the placement allows (used after scanning a board).
    mutating func inferCastlingFromPlacement() {
        castling = .all
        sanitizeCastling()
    }

    // MARK: Attack detection

    private static let knightDeltas = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    private static let kingDeltas = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    private static let rookDirs = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    private static let bishopDirs = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    func kingSquare(_ color: PieceColor) -> Square? {
        let k = Piece(color, .king)
        guard let i = board.firstIndex(where: { $0 == k }) else { return nil }
        return Square(i)
    }

    /// True if `sq` is attacked by any piece of `attacker`.
    func isAttacked(_ sq: Square, by attacker: PieceColor) -> Bool {
        // Pawns: a white pawn attacks diagonally upward, so look one rank below the target.
        let pawnDir = attacker == .white ? -1 : 1
        for df in [-1, 1] {
            if let s = sq.offset(df: df, dr: pawnDir), self[s] == Piece(attacker, .pawn) { return true }
        }
        for (df, dr) in Self.knightDeltas {
            if let s = sq.offset(df: df, dr: dr), self[s] == Piece(attacker, .knight) { return true }
        }
        for (df, dr) in Self.kingDeltas {
            if let s = sq.offset(df: df, dr: dr), self[s] == Piece(attacker, .king) { return true }
        }
        for (df, dr) in Self.rookDirs {
            var cur = sq
            while let s = cur.offset(df: df, dr: dr) {
                if let p = self[s] {
                    if p.color == attacker && (p.kind == .rook || p.kind == .queen) { return true }
                    break
                }
                cur = s
            }
        }
        for (df, dr) in Self.bishopDirs {
            var cur = sq
            while let s = cur.offset(df: df, dr: dr) {
                if let p = self[s] {
                    if p.color == attacker && (p.kind == .bishop || p.kind == .queen) { return true }
                    break
                }
                cur = s
            }
        }
        return false
    }

    func isInCheck(_ color: PieceColor) -> Bool {
        guard let k = kingSquare(color) else { return false }
        return isAttacked(k, by: color.opposite)
    }

    var inCheck: Bool { isInCheck(sideToMove) }

    // MARK: Move generation

    func pseudoLegalMoves() -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(64)
        let us = sideToMove
        for i in 0..<64 {
            guard let p = board[i], p.color == us else { continue }
            let from = Square(i)
            switch p.kind {
            case .pawn:
                let dir = us == .white ? 1 : -1
                let startRank = us == .white ? 1 : 6
                let promoRank = us == .white ? 7 : 0
                func add(_ to: Square) {
                    if to.rank == promoRank {
                        for k in [PieceKind.queen, .rook, .bishop, .knight] { moves.append(Move(from: from, to: to, promotion: k)) }
                    } else {
                        moves.append(Move(from: from, to: to))
                    }
                }
                if let one = from.offset(df: 0, dr: dir), self[one] == nil {
                    add(one)
                    if from.rank == startRank, let two = from.offset(df: 0, dr: 2 * dir), self[two] == nil {
                        moves.append(Move(from: from, to: two))
                    }
                }
                for df in [-1, 1] {
                    guard let t = from.offset(df: df, dr: dir) else { continue }
                    if let target = self[t], target.color != us {
                        add(t)
                    } else if t == enPassant, self[t] == nil {
                        moves.append(Move(from: from, to: t))
                    }
                }
            case .knight:
                for (df, dr) in Self.knightDeltas {
                    if let t = from.offset(df: df, dr: dr), self[t]?.color != us { moves.append(Move(from: from, to: t)) }
                }
            case .king:
                for (df, dr) in Self.kingDeltas {
                    if let t = from.offset(df: df, dr: dr), self[t]?.color != us { moves.append(Move(from: from, to: t)) }
                }
                moves.append(contentsOf: castlingMoves())
            case .bishop, .rook, .queen:
                var dirs: [(Int, Int)] = []
                if p.kind != .bishop { dirs += Self.rookDirs }
                if p.kind != .rook { dirs += Self.bishopDirs }
                for (df, dr) in dirs {
                    var cur = from
                    while let t = cur.offset(df: df, dr: dr) {
                        if let target = self[t] {
                            if target.color != us { moves.append(Move(from: from, to: t)) }
                            break
                        }
                        moves.append(Move(from: from, to: t))
                        cur = t
                    }
                }
            }
        }
        return moves
    }

    private func castlingMoves() -> [Move] {
        let us = sideToMove
        let them = us.opposite
        let base = us == .white ? 0 : 56
        guard board[base + 4] == Piece(us, .king), !isAttacked(Square(base + 4), by: them) else { return [] }
        var out: [Move] = []
        let kRight: CastlingRights = us == .white ? .whiteKing : .blackKing
        let qRight: CastlingRights = us == .white ? .whiteQueen : .blackQueen
        if castling.contains(kRight), board[base + 7] == Piece(us, .rook),
           board[base + 5] == nil, board[base + 6] == nil,
           !isAttacked(Square(base + 5), by: them), !isAttacked(Square(base + 6), by: them) {
            out.append(Move(from: Square(base + 4), to: Square(base + 6)))
        }
        if castling.contains(qRight), board[base + 0] == Piece(us, .rook),
           board[base + 1] == nil, board[base + 2] == nil, board[base + 3] == nil,
           !isAttacked(Square(base + 3), by: them), !isAttacked(Square(base + 2), by: them) {
            out.append(Move(from: Square(base + 4), to: Square(base + 2)))
        }
        return out
    }

    func legalMoves() -> [Move] {
        let us = sideToMove
        return pseudoLegalMoves().filter { m in
            var copy = self
            copy.applyUnchecked(m)
            return !copy.isInCheck(us)
        }
    }

    func isLegal(_ move: Move) -> Bool { legalMoves().contains(move) }

    /// Finds the legal move matching `uci`, tolerating a missing promotion suffix (defaults to queen).
    func legalMove(fromUCI uci: String) -> Move? {
        guard let m = Move(uci: uci) else { return nil }
        let legal = legalMoves()
        if legal.contains(m) { return m }
        if m.promotion == nil {
            let q = Move(from: m.from, to: m.to, promotion: .queen)
            if legal.contains(q) { return q }
        }
        return nil
    }

    // MARK: Making moves

    func isCastle(_ m: Move) -> Bool {
        self[m.from]?.kind == .king && abs(m.to.file - m.from.file) == 2
    }

    func isEnPassant(_ m: Move) -> Bool {
        self[m.from]?.kind == .pawn && m.from.file != m.to.file && self[m.to] == nil
    }

    func capturedPiece(_ m: Move) -> Piece? {
        if isEnPassant(m) { return Piece(sideToMove.opposite, .pawn) }
        return self[m.to]
    }

    /// Every square whose contents change when `m` is played (used by the camera move detector).
    func changedSquares(_ m: Move) -> [Square] {
        var s = [m.from, m.to]
        if isCastle(m) {
            let base = m.from.rank * 8
            if m.to.file == 6 { s += [Square(base + 7), Square(base + 5)] } else { s += [Square(base + 0), Square(base + 3)] }
        } else if isEnPassant(m) {
            s.append(Square(file: m.to.file, rank: m.from.rank))
        }
        return s
    }

    /// Applies a move without legality checks. Callers must pass a legal (or pseudo-legal) move.
    mutating func applyUnchecked(_ m: Move) {
        guard let piece = self[m.from] else { return }
        let us = sideToMove
        let wasCapture = self[m.to] != nil || isEnPassant(m)

        if isEnPassant(m) {
            self[Square(file: m.to.file, rank: m.from.rank)] = nil
        }
        if isCastle(m) {
            let base = m.from.rank * 8
            if m.to.file == 6 {
                self[Square(base + 5)] = self[Square(base + 7)]
                self[Square(base + 7)] = nil
            } else {
                self[Square(base + 3)] = self[Square(base + 0)]
                self[Square(base + 0)] = nil
            }
        }
        self[m.to] = m.promotion.map { Piece(us, $0) } ?? piece
        self[m.from] = nil

        // Castling rights
        if piece.kind == .king {
            castling.remove(us == .white ? [.whiteKing, .whiteQueen] : [.blackKing, .blackQueen])
        }
        for sq in [m.from, m.to] {
            switch sq.index {
            case 0: castling.remove(.whiteQueen)
            case 7: castling.remove(.whiteKing)
            case 56: castling.remove(.blackQueen)
            case 63: castling.remove(.blackKing)
            default: break
            }
        }

        if piece.kind == .pawn && abs(m.to.rank - m.from.rank) == 2 {
            enPassant = Square(file: m.from.file, rank: (m.from.rank + m.to.rank) / 2)
        } else {
            enPassant = nil
        }
        halfmoveClock = (piece.kind == .pawn || wasCapture) ? 0 : halfmoveClock + 1
        if us == .black { fullmoveNumber += 1 }
        sideToMove = us.opposite
    }

    /// Returns the position after a legal move, or nil if the move is illegal.
    func playing(_ m: Move) -> Position? {
        guard isLegal(m) else { return nil }
        var copy = self
        copy.applyUnchecked(m)
        return copy
    }

    // MARK: Validation

    enum ValidationError: LocalizedError {
        case kingCount(PieceColor), pawnOnBackRank, opponentInCheck
        var errorDescription: String? {
            switch self {
            case .kingCount(let c): return "\(c.name) must have exactly one king."
            case .pawnOnBackRank: return "Pawns cannot stand on the first or last rank."
            case .opponentInCheck: return "The side not to move is in check — check whose turn it is."
            }
        }
    }

    func validate() -> ValidationError? {
        for c in PieceColor.allCases where board.filter({ $0 == Piece(c, .king) }).count != 1 {
            return .kingCount(c)
        }
        for f in 0..<8 {
            if board[f]?.kind == .pawn || board[56 + f]?.kind == .pawn { return .pawnOnBackRank }
        }
        if isInCheck(sideToMove.opposite) { return .opponentInCheck }
        return nil
    }

    // MARK: Game state

    enum Outcome: Equatable { case checkmate(winner: PieceColor), stalemate }

    var outcome: Outcome? {
        guard legalMoves().isEmpty else { return nil }
        return inCheck ? .checkmate(winner: sideToMove.opposite) : .stalemate
    }
}
