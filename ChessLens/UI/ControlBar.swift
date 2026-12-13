import SwiftUI

/// Thumb-reachable control row at the bottom of the screen.
struct ControlBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 0) {
            boardMenu
            divider
            toggleButton(on: settings.voiceEnabled, onIcon: "speaker.wave.2.fill", offIcon: "speaker.slash.fill", title: "Voice") {
                settings.voiceEnabled.toggle()
            }
            divider
            toggleButton(on: settings.hologramEnabled, onIcon: "cube.transparent.fill", offIcon: "cube.transparent", title: "Hologram") {
                settings.hologramEnabled.toggle()
            }
            divider
            toggleButton(on: model.torchOn, onIcon: "flashlight.on.fill", offIcon: "flashlight.off.fill", title: "Light") {
                model.toggleTorch()
            }
            divider
            barButton(icon: "slider.horizontal.3", title: "Settings") { model.showSettings = true }
        }
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .sensoryFeedback(.selection, trigger: settings.voiceEnabled)
        .sensoryFeedback(.selection, trigger: settings.hologramEnabled)
    }

    private var divider: some View { Divider().frame(height: 28) }

    private var boardMenu: some View {
        Menu {
            Section("Board") {
                Button { model.beginSearching() } label: { Label("Find board again", systemImage: "viewfinder") }
                Button { model.startAdjusting() } label: { Label("Adjust corners", systemImage: "hand.draw") }
                    .disabled(model.phase != .tracking)
                Button { model.rotateBoard() } label: { Label("Rotate 90°", systemImage: "rotate.right") }
                    .disabled(model.phase != .tracking)
            }
            Section("Position") {
                Button { model.scanBoard() } label: {
                    Label(model.classifierAvailable ? "Scan pieces (Core ML)" : "Scan pieces (model not installed)", systemImage: "camera.metering.matrix")
                }
                .disabled(model.phase != .tracking || model.scanning)
                Button { model.openEditor() } label: { Label("Edit position", systemImage: "square.grid.3x3.square") }
                Button { model.showMovePicker = true } label: { Label("Enter a move", systemImage: "keyboard") }
                Button { model.undoLastMove(pickCorrection: false) } label: { Label("Undo last move", systemImage: "arrow.uturn.backward") }
                Button(role: .destructive) { model.newGame() } label: { Label("New game", systemImage: "arrow.counterclockwise") }
            }
        } label: {
            barLabel(icon: model.scanning ? "hourglass" : "square.grid.3x3.fill", title: "Board", highlighted: false)
        }
    }

    private func toggleButton(on: Bool, onIcon: String, offIcon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(icon: on ? onIcon : offIcon, title: title, highlighted: on) }
            .accessibilityValue(on ? "On" : "Off")
    }

    private func barButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(icon: icon, title: title, highlighted: false) }
    }

    private func barLabel(icon: String, title: String, highlighted: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 20, weight: .semibold))
                .frame(height: 24)
            Text(title).font(.caption2.weight(.medium))
        }
        .foregroundStyle(highlighted ? Color.cyan : Color.primary)
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
    }
}
