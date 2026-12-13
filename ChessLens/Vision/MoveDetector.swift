import Foundation

/// Infers which legal move was played from per-square image changes.
///
/// The observed change vector (64 values) is compared with the change pattern every legal move
/// would produce: its from/to squares (plus rook or en-passant squares), and a weaker "spill"
/// onto the square behind each one, because a tall piece seen at an angle covers it too.
/// Two-move combinations are also scored so a quick reply by the opponent is not lost.
struct MoveDetector {
    enum Result: Equatable {
        case noChange
        case move(Move)
        case twoMoves(Move, Move)
        case ambiguous([Move])
        case unexplained
    }

    var sensitivity: Float = 1.0   // >1 = reacts to smaller changes

    private var changeThreshold: Float { 0.32 / sensitivity }

    func detect(change raw: [Float], position: Position, away: (df: Int, dr: Int)) -> Result {
        // Remove the noise floor so lighting flicker does not count as change.
        let sorted = raw.sorted()
        let floor = sorted[32]
        let c = raw.map { max(0, $0 - floor) }
        guard let peak = c.max(), peak > changeThreshold else { return .noChange }
        let significant = c.filter { $0 > changeThreshold * 0.6 }.count
        guard significant >= 2 else { return .noChange }  // a single-square blip is not a move

        let legal = position.legalMoves()
        guard !legal.isEmpty else { return .unexplained }

        // Collapse promotion variants – they look identical; promotion piece is chosen later.
        var seen = Set<String>()
        let candidates = legal.filter { seen.insert("\($0.from.index)-\($0.to.index)").inserted }

        var scored: [(Move, Float)] = candidates.map { m in
            (m, cosine(c, expected(position.changedSquares(m), away: away)))
        }
        scored.sort { $0.1 > $1.1 }

        let best = scored[0]
        let second = scored.count > 1 ? scored[1].1 : 0
        let changed = position.changedSquares(best.0)
        let endpointsChanged = changed.prefix(2).allSatisfy { c[$0.index] > changeThreshold * 0.5 }

        if best.1 >= 0.72, best.1 - second >= 0.06, endpointsChanged {
            return .move(promoteDefault(best.0, position))
        }

        // Try two-ply sequences (our move + their reply) if no single move explains the change.
        if best.1 < 0.72 {
            var pairBest: (Move, Move, Float)?
            var pairSecond: Float = 0
            for (m1, s1) in scored.prefix(12) where s1 > 0.3 {
                guard let after = position.playing(promoteDefault(m1, position)) else { continue }
                var seen2 = Set<String>()
                for m2 in after.legalMoves() where seen2.insert("\(m2.from.index)-\(m2.to.index)").inserted {
                    let squares = position.changedSquares(m1) + after.changedSquares(m2)
                    let s = cosine(c, expected(squares, away: away))
                    if s > (pairBest?.2 ?? 0) {
                        pairSecond = pairBest?.2 ?? 0
                        pairBest = (m1, m2, s)
                    } else if s > pairSecond {
                        pairSecond = s
                    }
                }
            }
            if let p = pairBest, p.2 >= 0.8, p.2 - pairSecond >= 0.06, p.2 > best.1 + 0.05 {
                let m1 = promoteDefault(p.0, position)
                let after = position.playing(m1)!
                return .twoMoves(m1, promoteDefault(p.1, after))
            }
        }

        if best.1 >= 0.5 {
            return .ambiguous(scored.prefix(4).filter { $0.1 >= best.1 - 0.15 }.map { promoteDefault($0.0, position) })
        }
        return .unexplained
    }

    private func promoteDefault(_ m: Move, _ position: Position) -> Move {
        if position[m.from]?.kind == .pawn, m.to.rank == 0 || m.to.rank == 7 {
            return Move(from: m.from, to: m.to, promotion: m.promotion ?? .queen)
        }
        return m
    }

    private func expected(_ squares: [Square], away: (df: Int, dr: Int)) -> [Float] {
        var e = [Float](repeating: 0, count: 64)
        for s in squares {
            e[s.index] = 1
        }
        for s in squares {
            if let b = s.offset(df: away.df, dr: away.dr), e[b.index] < 1 {
                e[b.index] = max(e[b.index], 0.45)
            }
        }
        return e
    }

    private func cosine(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<64 { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (sqrt(na) * sqrt(nb))
    }
}
