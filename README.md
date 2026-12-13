# ChessLens: real-time AR chess assistant for iPhone 15 Pro

A native Swift / SwiftUI app. You point the camera at a physical chessboard. The app works out what has been played, Stockfish calculates the best move, a voice reads it out, and a cyan hologram anchored to the real board shows which piece to move and where it goes.

| Area | Technology |
|---|---|
| Camera + world tracking | ARKit (`ARWorldTrackingConfiguration`, LiDAR scene depth, plane detection) |
| Board finding | Vision `VNDetectRectanglesRequest`, raycast onto the table, checker-pattern/grid-line refinement |
| Move detection | Per-square image descriptors, hand-pose gating (`VNDetectHumanHandPoseRequest`), legal-move-constrained inference |
| Whole-board piece recognition | Core ML image classifier (13 classes) on upright per-square crops, trained on your own set |
| Engine | **Official Stockfish 17.1 C++ source** compiled into the app (NEON + dot-product, NNUE) |
| Rules / legality | Full Swift move generator (perft-verified), so every suggestion is checked before it is shown |
| Voice | `AVSpeechSynthesizer`, best installed Premium/Enhanced English voice, replay + mute |
| Hologram | RealityKit with procedural meshes on an `ARAnchor`: arc arrow, light column, destination marker, particles |
| Camera permission | AVFoundation (`AVCaptureDevice.requestAccess`), torch through ARKit's capture device |

---

## 1. Build and install (Mac required)

iOS apps can only be built with Xcode on a Mac. ARKit needs a real device, so the Simulator won't work.

**You need:** macOS with Xcode 15.3 or newer, an iPhone 15 Pro (or any LiDAR iPhone) on iOS 17+, and an Apple ID (a free one works for personal installs).

```bash
brew install xcodegen                 # generates the .xcodeproj from project.yml
cd ChessLens
./scripts/fetch_stockfish.sh          # clones Stockfish 17.1 + downloads its 2 NNUE nets (~110 MB)
xcodegen generate
open ChessLens.xcodeproj
```

In Xcode, select the **ChessLens** target, go to *Signing & Capabilities*, choose your **Team**, then plug in the iPhone and press **Run**. The first time, trust the developer profile on the phone under *Settings › General › VPN & Device Management*.

> The fetch script renames Stockfish's `main()` to `stockfish_main()` so the engine can run as a library inside the app. If you pick a different version (`SF_TAG=sf_17 ./scripts/fetch_stockfish.sh`), rerun `xcodegen generate`.


### No Mac? Build on GitHub and install from Windows
1. Create a **public** repository on GitHub (public repos get free macOS build minutes) and upload this folder, including the `.github` folder.
2. Open the **Actions** tab. The *Build iOS app* workflow runs automatically and takes about 10–20 minutes. Open the finished run and download **ChessLens-ipa**.
   If the build fails, download **build-log** and look for lines containing `error:`.
3. On Windows, install **Sideloadly** (sideloadly.io) plus the website (non-Microsoft-Store) versions of **iTunes** and **iCloud**.
4. Plug in the iPhone, drag `ChessLens.ipa` into Sideloadly, enter your Apple ID and click **Start**.
5. On the iPhone, turn on *Settings › Privacy & Security › Developer Mode* (it restarts), then trust your Apple ID under *Settings › General › VPN & Device Management*.

With a free Apple ID, sideloaded apps expire after **7 days**. Re-run Sideloadly to refresh it; your settings and data are kept.

---

## 2. Using it

1. **Set up the pieces in the starting position.** Hold the phone about 40–60 cm away at roughly a 45° angle, with the whole board in frame.
2. **Lock the board.** A dashed cyan outline appears when the board is found. Hold still and it locks automatically, or tap **Lock board**. The app trims any wooden border down to the 8×8 grid and works out where White sits from the brightness of the pieces.
   * If the outline isn't found (borderless boards or busy tables), tap **Place manually** and drag the four handles onto the grid corners.
   * A faint cyan outline and grid stays on the board so you can check alignment. Use **Board › Adjust corners** or **Rotate 90°** to fix it.
3. **Play.** Every time a move is completed (hand gone, image steady for about 0.5 s), the app updates the board, Stockfish re-analyses and the hologram and voice give the next move.
4. **Corrections**
   * If two moves are equally plausible, tap the right one from the chips that appear.
   * **Wrong?** next to the last detected move takes it back and opens a list of legal moves.
   * **Board › Edit position** lets you place pieces by hand, set the side to move and castling rights.
   * **Board › Scan pieces** recognises any position from scratch with the Core ML model (see §3).
5. **Settings:** choose which side(s) to assist, the voice and speaking rate, the depth at which a move is spoken, the number of engine lines, threads, hash, an optional depth limit, detection sensitivity, and the hologram/outline.

---

## 3. How recognition works

### Move tracking (works immediately, no training)
The board's four corners are anchored in 3D, so ARKit knows exactly where every square is in every frame, even as you move the phone. On each frame the app:

1. Warps the board to a top-down 256×256 image and computes a 4×4 descriptor plus texture for every square.
2. Skips the frame if a hand is over the board (Vision hand pose) or the image is still moving.
3. Once the image is steady, compares each square to the last confirmed position. It then scores **every legal move**, and every two-move sequence, by how well the squares that move should change (including castling rook squares, en-passant captures, and the "shadow" a tall piece casts on the square behind it from the camera's angle) match what actually changed.
4. Accepts the move if one clearly wins. Otherwise it asks you to choose.

Only legal moves can be detected, so the board state stays consistent. This needs no training and copes with different board styles, lighting and angles. Lighting drift is followed automatically.

### Whole-board recognition (Core ML, trained on your own set)
Identifying a position from scratch needs a piece classifier. No pre-trained model can recognise every chess set reliably, so the app **builds its own labelled dataset** from your set:

1. Turn on *Settings › Record training images*. While a game is tracked, every confirmed position saves 64 upright square crops, already labelled (the app knows what's on each square), to *Files › On My iPhone › ChessLens › ChessLensDataset*.
2. Play or replay one or two full games. Try varied lighting and angles, and include promotions if you can, so every piece type appears.
3. Copy the `ChessLensDataset` folder to your Mac and run:
   ```bash
   swift Training/TrainClassifier.swift ~/Downloads/ChessLensDataset
   ```
   (Or drag the folder into Xcode's **Create ML** app as an Image Classifier.)
4. Move `ChessPieceClassifier.mlmodel` into `ChessLens/Resources/`, run `xcodegen generate`, and rebuild. **Scan pieces** is now enabled. The scan result opens in the editor for review before it is used.

You can also train on a public chess-piece dataset, as long as its folders use the labels `empty, wP, wN, wB, wR, wQ, wK, bP, bN, bB, bR, bQ, bK`.

---

## 4. Tuning tips
* **False moves from shadows:** lower *Detection sensitivity*. **Missed moves on low-contrast sets:** raise it.
* Use **Light** (the torch) in dim rooms.
* A steadier, more top-down view gives cleaner detection, and a lower angle makes the hologram look better. About 45° balances the two.
* The default of 4 threads suits the A17 Pro (2 performance + 4 efficiency cores). Set a depth limit to save battery.

## 5. Project layout
```
project.yml                 XcodeGen spec (build flags for Stockfish: NEON, dotprod, NNUE files, -O3)
scripts/fetch_stockfish.sh  Fetches Stockfish source + NNUE nets
Training/TrainClassifier.swift  Create ML training script
ChessLens/
  App/        ChessLensApp, AppModel (central coordinator)
  Chess/      ChessTypes, ChessPosition (FEN, legal moves), MoveDescription (SAN, speech text)
  Engine/     StockfishBridge (.h/.mm, UCI over C++ streams), StockfishEngine (MultiPV client)
  Vision/     BoardGeometry, BoardImaging, BoardDetector, MoveDetector, PieceClassifier,
              FrameProcessor (real-time pipeline), TrainingDataRecorder
  AR/         ARCoordinator (session, anchors, torch), HologramRenderer, MeshFactory
  Speech/     MoveAnnouncer
  UI/         ContentView, SetupViews, AnalysisPanel, ControlBar, BoardEditorView, SettingsView
```

## 6. Licence note
Stockfish is GPLv3. Building the app for yourself is fine. If you ever **distribute** it (TestFlight, App Store, or sharing the IPA), the whole app must be released under GPLv3 with its source code available.

## 7. Fair-play note
Using engine help in rated or competitive games breaks the rules of every chess federation and online platform. Use it for analysis, training and casual games where everyone agrees.
