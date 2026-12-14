import SwiftUI

/// Draws the detected/adjustable board outline and, while adjusting, draggable corner handles.
struct BoardQuadOverlay: View {
    @EnvironmentObject private var model: AppModel
    private let labels = ["a1", "h1", "h8", "a8"]

    var body: some View {
        GeometryReader { _ in
            let pts = model.screenCorners
            if pts.count == 4 {
                ZStack {
                    Path { p in
                        p.addLines(pts)
                        p.closeSubpath()
                    }
                    .stroke(Color.cyan, style: StrokeStyle(lineWidth: 2.5, dash: model.phase == .searching ? [8, 6] : []))
                    .shadow(color: .cyan.opacity(0.8), radius: 6)

                    if model.phase == .adjusting {
                        ForEach(0..<4, id: \.self) { i in
                            CornerHandle(label: labels[i])
                                .position(pts[i])
                                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                    .onChanged { v in model.dragCorner(i, to: v.location) })
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(model.phase == .adjusting)
    }
}

private struct CornerHandle: View {
    let label: String
    var body: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 44, height: 44)
            Circle().stroke(Color.cyan, lineWidth: 2).frame(width: 44, height: 44)
            Circle().fill(Color.cyan).frame(width: 6, height: 6)
            Text(label).font(.caption2.bold()).offset(y: -32)
                .padding(2).background(.ultraThinMaterial, in: Capsule())
        }
        .contentShape(Circle())
    }
}

struct SearchingCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "viewfinder").font(.title2).foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.hasCandidate ? "Board found" : "Find the board").font(.headline)
                    Text(model.hasCandidate
                         ? (settings.autoLockBoard ? "Hold still to lock it, or tap Lock." : "Tap Lock when the outline matches.")
                         : "Frame the whole board from about 45°, with White's side nearest you.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let hint = model.searchHint, !model.hasCandidate {
                        Label(hint, systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.cyan)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Button { model.placeBoardManually() } label: {
                    Label("Place manually", systemImage: "hand.tap").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { model.lockDetectedBoard() } label: {
                    Label("Lock board", systemImage: "lock.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.hasCandidate)
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct AdjustingCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Align the corners").font(.headline)
            Text("Drag each handle onto the outer corner of the 8×8 grid (not the board's border). a1 is White's bottom-left.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button { model.beginSearching() } label: { Text("Auto-detect").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { model.finishAdjusting() } label: { Label("Done", systemImage: "checkmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// Shown when the camera saw a change it could not tie to exactly one legal move.
struct DetectionPromptCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.ambiguousMoves.isEmpty {
                Text("Which move was played?").font(.subheadline.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(model.ambiguousMoves, id: \.self) { d in
                            Button { model.chooseAmbiguous(d) } label: {
                                Text(d.san).font(.body.monospaced().bold()).padding(.horizontal, 6)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("Other…") { model.showMovePicker = true }.buttonStyle(.bordered)
                    }
                }
            } else {
                Label("The board changed in a way that doesn't match a legal move.", systemImage: "questionmark.square.dashed")
                    .font(.subheadline)
                HStack {
                    Button("Enter move") { model.showMovePicker = true }
                    Button("Edit board") { model.openEditor() }
                    if model.classifierAvailable { Button("Scan") { model.scanBoard() } }
                    Spacer()
                    Button("Ignore") { model.dismissChange() }.foregroundStyle(.secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}
