import CoreGraphics
import CoreML
import Foundation
import Vision

/// Core ML piece classifier for recognising an arbitrary position from scratch.
///
/// Expects an image classifier named `ChessPieceClassifier` (compiled into the app from
/// ChessLens/Resources/ChessPieceClassifier.mlmodel) with 13 labels:
/// `empty, wP, wN, wB, wR, wQ, wK, bP, bN, bB, bR, bQ, bK`.
/// Train it with Training/TrainClassifier.swift on the dataset the app records from your own board.
final class PieceClassifier {
    static let labels = ["empty"] + Piece.allPieces.map(\.label)

    private let model: VNCoreMLModel?

    init() {
        if let url = Bundle.main.url(forResource: "ChessPieceClassifier", withExtension: "mlmodelc"),
           let ml = try? MLModel(contentsOf: url, configuration: {
               let c = MLModelConfiguration(); c.computeUnits = .all; return c
           }()) {
            model = try? VNCoreMLModel(for: ml)
        } else {
            model = nil
        }
    }

    var isAvailable: Bool { model != nil }

    /// Label → probability for one square crop.
    func classify(_ crop: CGImage) -> [String: Float] {
        guard let model else { return [:] }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: crop, orientation: .up, options: [:])
        try? handler.perform([request])
        var out: [String: Float] = [:]
        for obs in (request.results as? [VNClassificationObservation]) ?? [] {
            out[obs.identifier] = obs.confidence
        }
        return out
    }

    /// Turns 64 probability tables into a legal-looking placement:
    /// exactly one king per side, no pawns on the back ranks.
    static func assemble(_ probs: [[String: Float]], sideToMove: PieceColor) -> Position {
        var pos = Position.empty
        var choice: [String] = probs.map { p in p.max(by: { $0.value < $1.value })?.key ?? "empty" }

        func ranked(_ i: Int, excluding: Set<String>) -> String {
            probs[i].filter { !excluding.contains($0.key) }.max(by: { $0.value < $1.value })?.key ?? "empty"
        }

        for color in ["w", "b"] {
            let king = color + "K"
            let kingSquares = (0..<64).filter { choice[$0] == king }
            let bestKing = (0..<64).max(by: { (probs[$0][king] ?? 0) < (probs[$1][king] ?? 0) })!
            for i in kingSquares where i != bestKing { choice[i] = ranked(i, excluding: ["wK", "bK"]) }
            choice[bestKing] = king
        }
        for i in 0..<64 where (i < 8 || i >= 56) && choice[i].hasSuffix("P") {
            choice[i] = ranked(i, excluding: ["wP", "bP", "wK", "bK"])
        }
        for i in 0..<64 { pos.board[i] = Piece(label: choice[i]) }
        pos.sideToMove = sideToMove
        pos.inferCastlingFromPlacement()
        return pos
    }
}
