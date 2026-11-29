import GameController
import SwiftUI

/// "Test Controllers": every controller macOS sees, read through GameController as a game reads it, live. Shows a phone
/// works before any game is open.
struct ControllerTestView: View {
    static let windowID = "controller-test"

    var body: some View {
        TimelineView(.animation) { _ in
            let pads = GCController.controllers().compactMap(\.extendedGamepad).map(PadState.init)
            VStack(alignment: .leading, spacing: 16) {
                if pads.isEmpty {
                    Text("No controllers. Open Padphone on an iPhone, or connect a controller.")
                        .foregroundStyle(.secondary)
                        .frame(width: 260, alignment: .leading)
                }
                ForEach(pads.indices, id: \.self) { index in
                    PadView(title: "Controller \(index + 1)", state: pads[index])
                }
            }
            .padding(20)
            .fixedSize()
        }
        // An accessory app is rarely frontmost: without this, GameController only reports input to the active app.
        .onAppear { GCController.shouldMonitorBackgroundEvents = true }
    }
}

/// One controller, read once a frame into plain values: SwiftUI redraws a view only when its values change.
private struct PadState: Equatable {
    var pressed: Set<String>
    var leftStick: SIMD2<Float>
    var rightStick: SIMD2<Float>

    init(_ pad: GCExtendedGamepad) {
        let buttons: [(String, GCControllerButtonInput?)] = [
            ("ZL", pad.leftTrigger), ("L", pad.leftShoulder), ("R", pad.rightShoulder), ("ZR", pad.rightTrigger),
            ("↑", pad.dpad.up), ("←", pad.dpad.left), ("→", pad.dpad.right), ("↓", pad.dpad.down),
            ("Y", pad.buttonY), ("X", pad.buttonX), ("B", pad.buttonB), ("A", pad.buttonA),
            ("−", pad.buttonOptions), ("⌂", pad.buttonHome), ("+", pad.buttonMenu),
            ("L stick", pad.leftThumbstickButton), ("R stick", pad.rightThumbstickButton),
        ]
        pressed = Set(buttons.compactMap { label, button in button?.isPressed == true ? label : nil })
        leftStick = [pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value]
        rightStick = [pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value]
    }
}

private struct PadView: View {
    let title: String
    let state: PadState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 12) {
                    HStack { chip("ZL"); chip("L") }
                    Stick(position: state.leftStick, isPressed: state.pressed.contains("L stick"))
                    Cross(top: chip("↑"), left: chip("←"), right: chip("→"), bottom: chip("↓"))
                }
                VStack(spacing: 8) { chip("−"); chip("⌂"); chip("+") }
                    .padding(.top, 32)
                VStack(spacing: 12) {
                    HStack { chip("R"); chip("ZR") }
                    // Where the phone has them; GameController reports them by label.
                    Cross(top: chip("X"), left: chip("Y"), right: chip("A"), bottom: chip("B"))
                    Stick(position: state.rightStick, isPressed: state.pressed.contains("R stick"))
                }
            }
        }
    }

    private func chip(_ label: String) -> Chip {
        Chip(label: label, isPressed: state.pressed.contains(label))
    }
}

private struct Chip: View {
    let label: String
    let isPressed: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .frame(minWidth: 28, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(isPressed ? Color.accentColor : Color.secondary.opacity(0.15)))
            .foregroundStyle(isPressed ? Color.white : Color.primary)
    }
}

private struct Cross: View {
    let top: Chip, left: Chip, right: Chip, bottom: Chip

    var body: some View {
        VStack(spacing: 2) {
            top
            HStack(spacing: 26) { left; right }
            bottom
        }
    }
}

private struct Stick: View {
    let position: SIMD2<Float>
    let isPressed: Bool

    var body: some View {
        ZStack {
            Circle().fill(isPressed ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15))
            Circle().fill(Color.accentColor)
                .frame(width: 16, height: 16)
                .offset(x: Double(position.x) * 26, y: Double(-position.y) * 26)
        }
        .frame(width: 70, height: 70)
    }
}
