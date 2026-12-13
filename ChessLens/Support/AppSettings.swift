import Foundation
import SwiftUI

enum AssistSide: String, CaseIterable, Identifiable {
    case white, black, both
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    func includes(_ c: PieceColor) -> Bool {
        switch self {
        case .both: return true
        case .white: return c == .white
        case .black: return c == .black
        }
    }
}

/// User preferences, persisted in UserDefaults.
final class AppSettings: ObservableObject {
    @AppStorage("voiceEnabled") var voiceEnabled = true
    @AppStorage("speechRate") var speechRate = 0.5
    @AppStorage("voiceIdentifier") var voiceIdentifier = ""
    @AppStorage("hologramEnabled") var hologramEnabled = true
    @AppStorage("showBoardOutline") var showBoardOutline = true
    @AppStorage("assistSide") var assistSideRaw = AssistSide.both.rawValue
    @AppStorage("multiPV") var multiPV = 3
    @AppStorage("threads") var threads = 4
    @AppStorage("hashMB") var hashMB = 128
    @AppStorage("maxDepth") var maxDepth = 0
    @AppStorage("announceDepth") var announceDepth = 18
    @AppStorage("sensitivity") var sensitivity = 1.0
    @AppStorage("recordTrainingData") var recordTrainingData = false
    @AppStorage("autoLockBoard") var autoLockBoard = true

    var assistSide: AssistSide {
        get { AssistSide(rawValue: assistSideRaw) ?? .both }
        set { assistSideRaw = newValue.rawValue }
    }

    var engineConfig: EngineConfig {
        EngineConfig(threads: threads, hashMB: hashMB, multiPV: multiPV, maxDepth: maxDepth)
    }
}
