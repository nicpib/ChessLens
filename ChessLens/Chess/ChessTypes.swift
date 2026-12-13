import Foundation

// MARK: - Colors and pieces

enum PieceColor: Int, CaseIterable, Codable {
    case white = 0, black = 1

    var opposite: PieceColor { self == .white ? .black : .white }
    var name: String { self == .white ? "White" : "Black" }
}

enum PieceKind: Int, CaseIterable, Codable {
    case pawn, knight, bishop, rook, queen, king

    var spokenName: String {
        switch self {
        case .pawn: return "Pawn"
        case .knight: return "Knight"
        case .bishop: return "Bishop"
        case .rook: return "Rook"
        case .queen: return "Queen"
        case .king: return "King"
        }
    }

    /// Uppercase SAN / FEN letter.
    var letter: Character {
        switch self {
        case .pawn: return "P"
        case .knight: return "N"
        case .bishop: return "B"
        case .rook: return "R"
        case .queen: return "Q"
        case .king: return "K"
        }
    }

    init?(letter: Character) {
        switch Character(letter.uppercased()) {
        case "P": self = .pawn
        case "N": self = .knight
        case "B": self = .bishop
        case "R": self = .rook
        case "Q": self = .queen
        case "K": self = .king
        default: return nil
        }
    }
}

struct Piece: Hashable, Codable {
    let color: PieceColor
    let kind: PieceKind

    /// FEN character: uppercase for white, lowercase for black.
    var fenChar: Character {
        color == .white ? kind.letter : Character(String(kind.letter).lowercased())
    }

    init(_ color: PieceColor, _ kind: PieceKind) {
        self.color = color
        self.kind = kind
    }

    init?(fenChar: Character) {
        guard let kind = PieceKind(letter: fenChar) else { return nil }
        self.kind = kind
        self.color = fenChar.isUppercase ? .white : .black
    }

    /// Classifier label, e.g. "wP", "bK".
    var label: String { (color == .white ? "w" : "b") + String(kind.letter) }

    init?(label: String) {
        guard label.count == 2, let first = label.first, let last = label.last,
              let kind = PieceKind(letter: last) else { return nil }
        switch first {
        case "w": self.color = .white
        case "b": self.color = .black
        default: return nil
        }
        self.kind = kind
    }

    var symbol: String {
        switch (color, kind) {
        case (.white, .king): return "♔"
        case (.white, .queen): return "♕"
        case (.white, .rook): return "♖"
        case (.white, .bishop): return "♗"
        case (.white, .knight): return "♘"
        case (.white, .pawn): return "♙"
        case (.black, .king): return "♚"
        case (.black, .queen): return "♛"
        case (.black, .rook): return "♜"
        case (.black, .bishop): return "♝"
        case (.black, .knight): return "♞"
        case (.black, .pawn): return "♟"
        }
    }

    static let allPieces: [Piece] = PieceColor.allCases.flatMap { c in PieceKind.allCases.map { Piece(c, $0) } }
}

// MARK: - Squares

/// Square index 0...63, a1 = 0, b1 = 1, ..., h8 = 63.
struct Square: Hashable, Codable, Comparable {
    let index: Int

    init(_ index: Int) {
        precondition((0..<64).contains(index))
        self.index = index
    }

    init(file: Int, rank: Int) {
        self.index = rank * 8 + file
    }

    init?(name: String) {
        let chars = Array(name.lowercased())
        guard chars.count == 2,
              let f = chars[0].asciiValue, let r = chars[1].asciiValue,
              f >= 97, f <= 104, r >= 49, r <= 56 else { return nil }
        self.index = Int(r - 49) * 8 + Int(f - 97)
    }

    var file: Int { index & 7 }
    var rank: Int { index >> 3 }
    var isLight: Bool { (file + rank) % 2 == 1 }

    var name: String {
        let f = Character(UnicodeScalar(97 + file)!)
        return "\(f)\(rank + 1)"
    }

    /// Text suited to speech synthesis, e.g. "E 4".
    var spokenName: String { "\(name.prefix(1).uppercased()) \(rank + 1)" }

    func offset(df: Int, dr: Int) -> Square? {
        let f = file + df, r = rank + dr
        guard (0..<8).contains(f), (0..<8).contains(r) else { return nil }
        return Square(file: f, rank: r)
    }

    static func < (lhs: Square, rhs: Square) -> Bool { lhs.index < rhs.index }
    static let all: [Square] = (0..<64).map { Square($0) }
}

// MARK: - Moves

struct Move: Hashable, Codable {
    let from: Square
    let to: Square
    var promotion: PieceKind?

    init(from: Square, to: Square, promotion: PieceKind? = nil) {
        self.from = from
        self.to = to
        self.promotion = promotion
    }

    init?(uci: String) {
        let s = Array(uci)
        guard s.count == 4 || s.count == 5,
              let from = Square(name: String(s[0...1])),
              let to = Square(name: String(s[2...3])) else { return nil }
        self.from = from
        self.to = to
        if s.count == 5 {
            guard let p = PieceKind(letter: s[4]), p != .pawn, p != .king else { return nil }
            self.promotion = p
        } else {
            self.promotion = nil
        }
    }

    var uci: String {
        var s = from.name + to.name
        if let p = promotion { s.append(Character(String(p.letter).lowercased())) }
        return s
    }
}

struct CastlingRights: OptionSet, Hashable, Codable {
    let rawValue: UInt8
    static let whiteKing = CastlingRights(rawValue: 1)
    static let whiteQueen = CastlingRights(rawValue: 2)
    static let blackKing = CastlingRights(rawValue: 4)
    static let blackQueen = CastlingRights(rawValue: 8)
    static let all: CastlingRights = [.whiteKing, .whiteQueen, .blackKing, .blackQueen]
}
