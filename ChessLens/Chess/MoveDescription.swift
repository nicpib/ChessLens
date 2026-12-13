import Foundation

/// Human-facing description of a legal move in a given position: SAN, a short label and the
/// sentence spoken by the voice assistant ("Knight from G 1 takes F 3, check").
struct MoveDescription: Hashable {
    let move: Move
    let piece: Piece
    let captured: Piece?
    let isCastleKingside: Bool
    let isCastleQueenside: Bool
    let isEnPassant: Bool
    let givesCheck: Bool
    let isMate: Bool
    let san: String

    init?(move: Move, in position: Position) {
        guard let piece = position[move.from], position.isLegal(move) else { return nil }
        self.move = move
        self.piece = piece
        self.captured = position.capturedPiece(move)
        let castle = position.isCastle(move)
        self.isCastleKingside = castle && move.to.file == 6
        self.isCastleQueenside = castle && move.to.file == 2
        self.isEnPassant = position.isEnPassant(move)

        var after = position
        after.applyUnchecked(move)
        self.givesCheck = after.inCheck
        self.isMate = after.inCheck && after.legalMoves().isEmpty

        // SAN
        var san: String
        if isCastleKingside {
            san = "O-O"
        } else if isCastleQueenside {
            san = "O-O-O"
        } else if piece.kind == .pawn {
            san = captured != nil ? "\(move.from.name.prefix(1))x\(move.to.name)" : move.to.name
            if let p = move.promotion { san += "=\(p.letter)" }
        } else {
            san = String(piece.kind.letter)
            let rivals = position.legalMoves().filter {
                $0.to == move.to && $0.from != move.from && position[$0.from] == piece
            }
            if !rivals.isEmpty {
                let sameFile = rivals.contains { $0.from.file == move.from.file }
                let sameRank = rivals.contains { $0.from.rank == move.from.rank }
                if !sameFile {
                    san += move.from.name.prefix(1)
                } else if !sameRank {
                    san += String(move.from.rank + 1)
                } else {
                    san += move.from.name
                }
            }
            if captured != nil { san += "x" }
            san += move.to.name
        }
        if isMate { san += "#" } else if givesCheck { san += "+" }
        self.san = san
    }

    /// Sentence for AVSpeechSynthesizer. Always includes piece, start square, destination and capture.
    var spokenText: String {
        var text: String
        if isCastleKingside {
            text = "Castle king side. King from \(move.from.spokenName) to \(move.to.spokenName)"
        } else if isCastleQueenside {
            text = "Castle queen side. King from \(move.from.spokenName) to \(move.to.spokenName)"
        } else {
            text = "\(piece.kind.spokenName) from \(move.from.spokenName)"
            if let cap = captured {
                text += " takes \(cap.kind.spokenName.lowercased()) on \(move.to.spokenName)"
                if isEnPassant { text += ", en passant" }
            } else {
                text += " to \(move.to.spokenName)"
            }
            if let promo = move.promotion {
                text += ", promote to \(promo.spokenName.lowercased())"
            }
        }
        if isMate { text += ". Checkmate." } else if givesCheck { text += ", check." } else { text += "." }
        return text
    }

    /// Compact on-screen label, e.g. "Knight g1 → f3".
    var displayText: String {
        if isCastleKingside { return "Castle kingside" }
        if isCastleQueenside { return "Castle queenside" }
        let verb = captured != nil ? "×" : "→"
        var s = "\(piece.kind.spokenName) \(move.from.name) \(verb) \(move.to.name)"
        if let p = move.promotion { s += " =\(p.letter)" }
        return s
    }
}
