import SwiftUI

struct AnalysisPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let best = model.best, model.isAssistTurn {
                bestMoveRow(best)
            } else if let outcome = model.position.outcome {
                Text(outcomeText(outcome)).font(.title3.bold())
            } else if !model.isAssistTurn {
                Label("Waiting for \(model.position.sideToMove.name)'s move", systemImage: "hourglass")
                    .font(.headline).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(engineWaitingText).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if expanded {
                alternatives
                HStack(alignment: .top, spacing: 12) {
                    MiniBoardView(position: model.position, highlight: model.isAssistTurn ? model.best?.description.move : nil)
                        .frame(width: 150, height: 150)
                    moveLog
                }
            }
            if let last = model.lastDetectedMove {
                HStack {
                    Image(systemName: "camera.viewfinder").foregroundStyle(.cyan)
                    Text(last).font(.footnote.monospaced())
                    Spacer()
                    Button { model.undoLastMove(pickCorrection: true) } label: {
                        Label("Wrong?", systemImage: "arrow.uturn.backward").font(.footnote)
                    }
                    .buttonStyle(.bordered).controlSize(.mini)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.spring(duration: 0.3)) { expanded.toggle() } }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(model.position.sideToMove == .white ? Color.white : Color.black)
                .overlay(Circle().stroke(.secondary, lineWidth: 1))
                .frame(width: 10, height: 10)
            Text("\(model.position.sideToMove.name) to move").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            if let a = model.analysis {
                Text(a.whiteEvalText).font(.caption.monospacedDigit().bold())
                Text("depth \(a.depth)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Image(systemName: expanded ? "chevron.down" : "chevron.up").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bestMoveRow(_ s: Suggestion) -> some View {
        HStack(spacing: 12) {
            Text(s.description.piece.symbol)
                .font(.system(size: 40))
                .frame(width: 52, height: 52)
                .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(s.description.san).font(.title.bold().monospaced())
                Text(s.description.displayText).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.replayVoice() } label: {
                Image(systemName: "speaker.wave.2.fill").font(.title3)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.bordered)
            .clipShape(Circle())
            .accessibilityLabel("Replay voice instruction")
        }
    }

    private var alternatives: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.suggestions.dropFirst()) { s in
                HStack {
                    Text("\(s.id).").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(s.description.san).font(.body.monospaced().bold())
                    Text(s.description.displayText).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(s.evalText).font(.caption.monospacedDigit())
                }
            }
        }
    }

    private var moveLog: some View {
        ScrollView {
            let log = model.moveLog
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(stride(from: 0, to: log.count, by: 2)), id: \.self) { i in
                    HStack {
                        Text("\(i / 2 + 1).").foregroundStyle(.secondary)
                        Text(log[i])
                        if i + 1 < log.count { Text(log[i + 1]) }
                    }
                    .font(.caption.monospaced())
                }
                if log.isEmpty { Text("No moves yet").font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 150)
    }

    private var engineWaitingText: String {
        switch model.engineState {
        case .failed(let m): return m
        case .ready: return "Analysing…"
        default: return "Starting Stockfish…"
        }
    }

    private func outcomeText(_ o: Position.Outcome) -> String {
        switch o {
        case .checkmate(let w): return "Checkmate — \(w.name) wins"
        case .stalemate: return "Stalemate"
        }
    }
}

struct EvalBar: View {
    let whiteEval: Double
    let text: String

    var body: some View {
        GeometryReader { g in
            let share = 1 / (1 + exp(-whiteEval / 2.5))   // logistic: ±4 pawns ≈ 83%
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.black.opacity(0.85))
                Rectangle().fill(Color.white).frame(height: g.size.height * share)
                    .animation(.easeInOut(duration: 0.4), value: share)
            }
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.cyan.opacity(0.7), lineWidth: 1))
        }
        .accessibilityLabel("Evaluation \(text)")
    }
}

struct MiniBoardView: View {
    let position: Position
    var highlight: Move?
    var flipped = false
    var onTap: ((Square) -> Void)?

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height) / 8
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { col in
                            let sq = square(row: row, col: col)
                            ZStack {
                                Rectangle().fill(sq.isLight ? Color(red: 0.86, green: 0.89, blue: 0.93) : Color(red: 0.42, green: 0.52, blue: 0.64))
                                if let h = highlight, h.from == sq || h.to == sq {
                                    Rectangle().fill(Color.cyan.opacity(h.from == sq ? 0.45 : 0.65))
                                }
                                if let p = position[sq] {
                                    Text(p.symbol).font(.system(size: side * 0.8))
                                        .foregroundStyle(.black)
                                        .minimumScaleFactor(0.3)
                                }
                            }
                            .frame(width: side, height: side)
                            .contentShape(Rectangle())
                            .onTapGesture { onTap?(sq) }
                        }
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func square(row: Int, col: Int) -> Square {
        flipped ? Square(file: 7 - col, rank: row) : Square(file: col, rank: 7 - row)
    }
}
