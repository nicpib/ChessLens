import AVFoundation
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Assistance") {
                    Picker("Suggest moves for", selection: Binding(get: { settings.assistSide }, set: { settings.assistSide = $0 })) {
                        ForEach(AssistSide.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section("Voice") {
                    Toggle("Speak recommended move", isOn: $settings.voiceEnabled)
                    VStack(alignment: .leading) {
                        Text("Speaking rate")
                        Slider(value: $settings.speechRate, in: 0.3...0.7)
                    }
                    Picker("Voice", selection: $settings.voiceIdentifier) {
                        Text("Automatic (best available)").tag("")
                        ForEach(MoveAnnouncer.availableVoices, id: \.identifier) { v in
                            Text("\(v.name) · \(v.language)\(qualityTag(v))").tag(v.identifier)
                        }
                    }
                    Stepper("Speak at depth ≥ \(settings.announceDepth)", value: $settings.announceDepth, in: 8...30)
                    Button("Test voice") { model.announcer.announce("Knight from G 1 to F 3.") }
                }

                Section {
                    Toggle("AR move hologram", isOn: $settings.hologramEnabled)
                    Toggle("Board outline", isOn: $settings.showBoardOutline)
                } header: { Text("Augmented reality") }

                Section {
                    Stepper("Lines shown: \(settings.multiPV)", value: $settings.multiPV, in: 1...5)
                    Stepper("Threads: \(settings.threads)", value: $settings.threads, in: 1...6)
                    Picker("Hash", selection: $settings.hashMB) {
                        ForEach([32, 64, 128, 256], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                    Stepper(settings.maxDepth == 0 ? "Depth: unlimited" : "Depth limit: \(settings.maxDepth)",
                            value: $settings.maxDepth, in: 0...40)
                } header: { Text("Stockfish") } footer: {
                    Text("Unlimited keeps analysing until the position changes. A depth limit saves battery.")
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("Move detection sensitivity")
                        Slider(value: $settings.sensitivity, in: 0.6...1.8)
                    }
                    Toggle("Lock board automatically", isOn: $settings.autoLockBoard)
                } header: { Text("Camera") } footer: {
                    Text("Raise sensitivity for low-contrast sets; lower it if shadows trigger false moves.")
                }

                Section {
                    LabeledContent("Piece model", value: model.classifierAvailable ? "Installed" : "Not installed")
                    Toggle("Record training images", isOn: $settings.recordTrainingData)
                    LabeledContent("Samples recorded", value: "\(model.datasetCount)")
                } header: { Text("Piece recognition (Core ML)") } footer: {
                    Text("While a game is tracked, every square is saved with its correct label to Files › On My iPhone › ChessLens › ChessLensDataset. Train ChessPieceClassifier from it on a Mac (see README) to enable scanning any position.")
                }

                Section("About") {
                    LabeledContent("Engine", value: "Stockfish (GPLv3)")
                    Link("Stockfish source code", destination: URL(string: "https://github.com/official-stockfish/Stockfish")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { model.refreshDatasetCount() }
        }
    }

    private func qualityTag(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return " · Premium"
        case .enhanced: return " · Enhanced"
        default: return ""
        }
    }
}
