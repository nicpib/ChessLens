import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Saves labelled square crops while you play, so the Core ML classifier can be trained on your
/// own board and pieces. Labels come for free: while tracking a game the app knows every square.
/// Files land in Documents/ChessLensDataset/<label>/…jpg (visible in the Files app).
final class TrainingDataRecorder {
    let root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ChessLensDataset", isDirectory: true)

    private let queue = DispatchQueue(label: "chesslens.dataset", qos: .utility)

    func save(crops: [(Square, CGImage)], position: Position) {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        queue.async {
            for (sq, image) in crops {
                let label = position[sq]?.label ?? "empty"
                // Keep classes roughly balanced: empties vastly outnumber pieces.
                if label == "empty" && Int.random(in: 0..<4) != 0 { continue }
                let dir = self.root.appendingPathComponent(label, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent("\(stamp)_\(sq.name).jpg")
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }
    }

    func sampleCount() -> Int {
        let fm = FileManager.default
        guard let labels = try? fm.contentsOfDirectory(atPath: root.path) else { return 0 }
        return labels.reduce(0) { $0 + ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent($1).path))?.count ?? 0) }
    }
}
