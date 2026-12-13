import RealityKit
import SwiftUI

struct ARViewContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.phase {
            case .needsPermission:
                ProgressView().tint(.white)
            case .permissionDenied:
                PermissionDeniedView()
            case .searching, .adjusting, .tracking:
                ARViewContainer(arView: model.ar.arView).ignoresSafeArea()
                BoardQuadOverlay()
                mainOverlay
            }
        }
        .onAppear { model.onAppear() }
        .sheet(isPresented: $model.showEditor) {
            BoardEditorView(seed: model.editorSeed ?? model.position) { model.commitEdited($0) }
        }
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        .sheet(isPresented: $model.showMovePicker) {
            MovePickerView(position: model.position) { model.pickedFromList($0) }
                .presentationDetents([.medium, .large])
        }
    }

    private var mainOverlay: some View {
        VStack(spacing: 10) {
            TopStatusBar()
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                if model.phase == .tracking, let a = model.analysis {
                    EvalBar(whiteEval: a.whiteEvalPawns ?? 0, text: a.whiteEvalText)
                        .frame(width: 14, height: 180)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            Group {
                switch model.phase {
                case .searching: SearchingCard()
                case .adjusting: AdjustingCard()
                case .tracking:
                    if !model.ambiguousMoves.isEmpty || model.unexplainedChange { DetectionPromptCard() }
                    AnalysisPanel()
                default: EmptyView()
                }
            }
            .padding(.horizontal, 12)
            ControlBar()
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .animation(.spring(duration: 0.3), value: model.banner)
        .animation(.spring(duration: 0.3), value: model.phase)
    }
}

// MARK: - Permission

struct PermissionDeniedView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill").font(.system(size: 48)).foregroundStyle(.cyan)
            Text("Camera access needed").font(.title2.bold())
            Text("ChessLens needs the camera to see your chessboard, recognise the pieces and place AR move hints on it.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
        .padding()
    }
}

// MARK: - Top status

struct TopStatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Label(statusText, systemImage: statusIcon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            engineBadge
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var engineBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu")
            switch model.engineState {
            case .ready: Text(model.analysis.map { "d\($0.depth)" } ?? "Stockfish")
            case .starting, .notStarted: ProgressView().controlSize(.mini)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .font(.footnote.monospacedDigit().weight(.semibold))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var statusText: String {
        if let m = model.trackingMessage { return m }
        switch model.phase {
        case .searching: return "Looking for the board"
        case .adjusting: return "Drag the corners onto the grid"
        case .tracking:
            let s = model.trackingStatus
            if !s.boardVisible { return "Keep the whole board in view" }
            if s.handPresent { return "Hand over board" }
            return s.stable ? "Watching the board" : "Hold steady"
        default: return ""
        }
    }

    private var statusIcon: String {
        switch model.phase {
        case .searching: return "viewfinder"
        case .adjusting: return "hand.draw"
        default:
            let s = model.trackingStatus
            if !s.boardVisible { return "exclamationmark.circle" }
            if s.handPresent { return "hand.raised.fill" }
            return s.stable ? "eye.fill" : "camera.metering.center.weighted"
        }
    }

    private var statusColor: Color {
        if model.trackingMessage != nil { return .orange }
        if model.phase == .tracking && model.trackingStatus.boardVisible && model.trackingStatus.stable { return .cyan }
        return .primary
    }
}

struct BannerView: View {
    let banner: Banner
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(banner.text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").font(.footnote.bold()) }
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .task(id: banner.id) {
            do {
                try await Task.sleep(for: .seconds(banner.kind == .warning ? 9 : 5))
                dismiss()
            } catch {}
        }
    }

    private var icon: String {
        switch banner.kind {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch banner.kind {
        case .info: return .cyan
        case .warning: return .orange
        case .success: return .green
        }
    }
}
