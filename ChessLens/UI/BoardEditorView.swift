import SwiftUI

/// Manual correction of the recognised position: tap a piece in the palette, then tap squares.
struct BoardEditorView: View {
    let onCommit: (Position) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var position: Position
    @State private var brush: Piece? = Piece(.white, .pawn)
    @State private var flipped = false
    @State private var error: String?

    init(seed: Position, onCommit: @escaping (Position) -> Void) {
        self.onCommit = onCommit
        _position = State(initialValue: seed)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    MiniBoardView(position: position, flipped: flipped) { sq in
                        position[sq] = (position[sq] == brush) ? nil : brush
                    }
                    .padding(.horizontal)

                    palette

                    VStack(spacing: 12) {
                        Picker("Side to move", selection: $position.sideToMove) {
                            Text("White to move").tag(PieceColor.white)
                            Text("Black to move").tag(PieceColor.black)
                        }
                        .pickerStyle(.segmented)

                        HStack {
                            castleToggle("White O-O", .whiteKing)
                            castleToggle("White O-O-O", .whiteQueen)
                        }
                        HStack {
                            castleToggle("Black O-O", .blackKing)
                            castleToggle("Black O-O-O", .blackQueen)
                        }

                        HStack {
                            Button("Start position") { position = .start }
                            Button("Clear") {
                                var p = Position.empty
                                p.sideToMove = position.sideToMove
                                position = p
                            }
                            Button { flipped.toggle() } label: { Label("Flip", systemImage: "arrow.up.arrow.down") }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal)

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.footnote).padding(.horizontal)
                    }
                    Text(position.fen).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).padding(.horizontal)
                }
                .padding(.vertical)
            }
            .navigationTitle("Edit position")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Use position") { commit() }.bold() }
            }
        }
    }

    private var palette: some View {
        VStack(spacing: 8) {
            ForEach(PieceColor.allCases, id: \.self) { color in
                HStack(spacing: 6) {
                    ForEach(PieceKind.allCases.reversed(), id: \.self) { kind in
                        let piece = Piece(color, kind)
                        Button { brush = piece } label: {
                            Text(piece.symbol).font(.system(size: 30))
                                .frame(width: 44, height: 44)
                                .background(brush == piece ? Color.cyan.opacity(0.35) : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Button { brush = nil } label: {
                Label("Eraser", systemImage: "eraser")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(brush == nil ? Color.cyan.opacity(0.35) : Color.secondary.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func castleToggle(_ title: String, _ right: CastlingRights) -> some View {
        Toggle(title, isOn: Binding(
            get: { position.castling.contains(right) },
            set: { on in if on { position.castling.insert(right) } else { position.castling.remove(right) } }))
            .toggleStyle(.button)
            .font(.footnote)
            .frame(maxWidth: .infinity)
    }

    private func commit() {
        var p = position
        p.sanitizeCastling()
        p.enPassant = nil
        if let e = p.validate() {
            error = e.localizedDescription
            return
        }
        onCommit(p)
        dismiss()
    }
}

/// Searchable list of every legal move, for entering or correcting a move by hand.
struct MovePickerView: View {
    let position: Position
    let onPick: (Move) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var moves: [MoveDescription] {
        position.legalMoves().compactMap { MoveDescription(move: $0, in: position) }
            .sorted { ($0.piece.kind.rawValue, $0.san) < ($1.piece.kind.rawValue, $1.san) }
            .filter { query.isEmpty || $0.san.localizedCaseInsensitiveContains(query) || $0.move.uci.contains(query.lowercased()) }
    }

    var body: some View {
        NavigationStack {
            List(moves, id: \.self) { d in
                Button {
                    onPick(d.move)
                    dismiss()
                } label: {
                    HStack {
                        Text(d.piece.symbol).font(.title2)
                        Text(d.san).font(.body.monospaced().bold())
                        Spacer()
                        Text(d.displayText).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            }
            .searchable(text: $query, prompt: "e.g. Nf3 or e2e4")
            .navigationTitle("\(position.sideToMove.name) to move")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
