import PadphoneCore
import SwiftUI

/// The play surface: draws `ControllerLayout` and the touches' state, over a `TouchSurface` that feeds the model.
struct ControllerScreen: View {
    let model: PadModel

    var body: some View {
        let layout = model.layout
        let pressed = model.tracker.buttons
        ZStack(alignment: .topLeading) {
            Background()
            ForEach(layout.buttons + layout.face, id: \.label) { button in
                ButtonView(button: button, isPressed: pressed.contains(button.button), scale: layout.scale)
                    .place(button.frame)
            }
            DPadView(pressed: pressed, scale: layout.scale)
                .place(layout.dpad.frame)
            ForEach(ControllerState.StickSide.allCases, id: \.self) { side in
                StickView(side: side, layout: layout, tracker: model.tracker, isClicked: pressed.contains(side == .left ? .leftStick : .rightStick))
            }
            TouchSurface(model: model)
            StatusPill(model: model)
                .place(layout.status)
            if let message = overlayMessage {
                ConnectionCard(title: message.title, detail: message.detail, action: model.leave)
                    .position(x: layout.screen.x / 2, y: layout.screen.y / 2)
            }
        }
        // The whole screen, from its top-left corner: the layout's coordinates are the screen's.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }

    private var overlayMessage: (title: String, detail: String)? {
        let mac = model.mac?.name ?? "the Mac"
        switch model.status {
        case .playing: return nil
        case .connecting: return ("Connecting…", mac)
        case .pending: return ("Waiting for approval on the Mac", "Click Allow in Padphone's menu on \(mac).")
        case .denied: return ("Denied on the Mac", "Allow this iPhone in Padphone's menu on \(mac).")
        case .lost: return ("Connection lost", "Reconnecting to \(mac)…")
        }
    }
}

private extension View {
    func place(_ rect: ControllerLayout.Rect) -> some View {
        frame(width: rect.width, height: rect.height).position(x: rect.center.x, y: rect.center.y)
    }
}

private enum Palette {
    static let fill = Color.white.opacity(0.08)
    static let stroke = Color.white.opacity(0.22)
    static let label = Color.white.opacity(0.85)
    static let pressed = Color.white.opacity(0.85)
    static let pressedLabel = Color.black
}

private struct Background: View {
    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.08)
            RadialGradient(colors: [Color(red: 0.0, green: 0.55, blue: 0.85).opacity(0.18), .clear], center: .leading, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Color(red: 0.95, green: 0.25, blue: 0.25).opacity(0.16), .clear], center: .trailing, startRadius: 0, endRadius: 420)
        }
    }
}

private struct ButtonView: View {
    let button: ControllerLayout.Button
    let isPressed: Bool
    let scale: Double

    var body: some View {
        ZStack {
            shape.fill(isPressed ? Palette.pressed : Palette.fill)
            shape.stroke(Palette.stroke, lineWidth: 1.5)
            label
                .foregroundStyle(isPressed ? Palette.pressedLabel : Palette.label)
        }
    }

    private var shape: AnyShape {
        if button.button == .capture { return AnyShape(RoundedRectangle(cornerRadius: 8 * scale)) }
        return button.shape == .circle ? AnyShape(Circle()) : AnyShape(Capsule())
    }

    @ViewBuilder private var label: some View {
        switch button.button {
        case .minus: Image(systemName: "minus").font(.system(size: 16 * scale, weight: .bold))
        case .plus: Image(systemName: "plus").font(.system(size: 16 * scale, weight: .bold))
        case .home: Image(systemName: "house.fill").font(.system(size: 15 * scale))
        case .capture: Circle().frame(width: 12 * scale, height: 12 * scale)
        default: Text(button.label).font(.system(size: (button.shape == .circle ? 24 : 18) * scale, weight: .bold, design: .rounded))
        }
    }
}

private struct DPadView: View {
    let pressed: ControllerState.Buttons
    let scale: Double

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size.width
            let arm = size * 0.3
            ZStack {
                Circle().fill(Palette.fill.opacity(0.5))
                Circle().stroke(Palette.stroke.opacity(0.5), lineWidth: 1)
                arrow(.up, "chevron.up", arm).offset(y: -size * 0.29)
                arrow(.down, "chevron.down", arm).offset(y: size * 0.29)
                arrow(.left, "chevron.left", arm).offset(x: -size * 0.29)
                arrow(.right, "chevron.right", arm).offset(x: size * 0.29)
            }
            .frame(width: size, height: size)
        }
    }

    private func arrow(_ direction: ControllerState.Buttons, _ symbol: String, _ side: Double) -> some View {
        let isPressed = pressed.contains(direction)
        return ZStack {
            RoundedRectangle(cornerRadius: 10 * scale).fill(isPressed ? Palette.pressed : Palette.fill)
            RoundedRectangle(cornerRadius: 10 * scale).stroke(Palette.stroke, lineWidth: 1.5)
            Image(systemName: symbol)
                .font(.system(size: 18 * scale, weight: .bold))
                .foregroundStyle(isPressed ? Palette.pressedLabel : Palette.label)
        }
        .frame(width: side, height: side)
    }
}

private struct StickView: View {
    let side: ControllerState.StickSide
    let layout: ControllerLayout
    let tracker: TouchTracker
    let isClicked: Bool

    var body: some View {
        let radius = layout.stick(side).radius
        let base = tracker.stickBase(side), knob = tracker.stickKnob(side)
        let isActive = base != layout.stick(side).home || knob != base
        ZStack {
            Circle()
                .fill(Palette.fill.opacity(isActive ? 1.2 : 0.7))
                .overlay(Circle().stroke(Palette.stroke, lineWidth: 1.5))
                .frame(width: 2 * radius, height: 2 * radius)
                .position(x: base.x, y: base.y)
            Circle()
                .fill(isClicked ? Palette.pressed : Color.white.opacity(isActive ? 0.4 : 0.22))
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1.5))
                .overlay(Text(side == .left ? "L" : "R").font(.system(size: 14 * layout.scale, weight: .bold, design: .rounded))
                    .foregroundStyle(isClicked ? Palette.pressedLabel : Palette.label.opacity(0.7)))
                .frame(width: 0.9 * radius, height: 0.9 * radius)
                .position(x: knob.x, y: knob.y)
        }
        .allowsHitTesting(false)
    }
}

/// Top middle: the player number, the link with its round trip, and its health. Opens the settings.
private struct StatusPill: View {
    let model: PadModel

    var body: some View {
        Button { model.showsSettings = true } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(model.player > 0 ? "P\(model.player)" : "P–")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                if let link = model.linkKind {
                    Image(systemName: link.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(link.description)
                }
                Text(model.roundTripMs.map { String(format: $0 < 10 ? "%.1f ms" : "%.0f ms", $0) } ?? "– ms")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Palette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var color: Color {
        switch model.status {
        case .playing: model.roundTripMs.map { $0 < 20 ? .green : .yellow } ?? .green
        case .connecting, .pending: .orange
        case .denied, .lost: .red
        }
    }
}

private struct ConnectionCard: View {
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Cancel", role: .cancel, action: action)
                .buttonStyle(.bordered)
        }
        .padding(20)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial))
    }
}
