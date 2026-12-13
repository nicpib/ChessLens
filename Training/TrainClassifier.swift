// Trains the ChessPieceClassifier Core ML model on a Mac from the dataset the app records.
//
//   1. On the iPhone: Settings › "Record training images" ON, track one or two full games.
//   2. Copy Files › On My iPhone › ChessLens › ChessLensDataset to your Mac (AirDrop / Finder).
//   3. swift Training/TrainClassifier.swift ~/Downloads/ChessLensDataset
//   4. Move the produced ChessPieceClassifier.mlmodel into ChessLens/Resources/,
//      run `xcodegen generate`, rebuild. "Scan pieces" is now enabled.
//
// Folders must be named after the labels: empty, wP, wN, wB, wR, wQ, wK, bP, bN, bB, bR, bQ, bK.

import CreateML
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: swift TrainClassifier.swift <dataset folder> [output.mlmodel]")
    exit(1)
}
let dataset = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath)
let output = URL(fileURLWithPath: args.count >= 3 ? args[2] : "ChessPieceClassifier.mlmodel")

let expected = ["empty", "wP", "wN", "wB", "wR", "wQ", "wK", "bP", "bN", "bB", "bR", "bQ", "bK"]
let present = (try? FileManager.default.contentsOfDirectory(atPath: dataset.path)) ?? []
let missing = expected.filter { !present.contains($0) }
if !missing.isEmpty {
    print("warning: no samples yet for \(missing.joined(separator: ", ")) — those pieces cannot be recognised until you add some.")
}

let parameters = MLImageClassifier.ModelParameters(
    validation: .split(strategy: .automatic),
    maxIterations: 60,
    augmentation: [.crop, .exposure, .blur, .noise, .flip]
)

print("Training on \(dataset.path) …")
let classifier = try MLImageClassifier(trainingData: .labeledDirectories(at: dataset), parameters: parameters)
let trainAcc = (1 - classifier.trainingMetrics.classificationError) * 100
let valAcc = (1 - classifier.validationMetrics.classificationError) * 100
print(String(format: "Training accuracy %.1f%%, validation accuracy %.1f%%", trainAcc, valAcc))

let metadata = MLModelMetadata(author: "ChessLens", shortDescription: "Chess piece classifier (13 classes) for ChessLens", version: "1.0")
try classifier.write(to: output, metadata: metadata)
print("Saved \(output.path)")
