import PadphoneCore
import SwiftUI

/// A link's icon, sized like an SF Symbol of `size` points: on the phone's status pill and in its Settings, and in the
/// Mac's menu. Bluetooth is drawn: SF Symbols has no Bluetooth rune.
struct LinkIcon: View {
    let kind: LinkKind
    let size: Double
    var weight: Font.Weight = .semibold

    var body: some View {
        Group {
            switch kind {
            case .usb: symbol("cable.connector")
            case .wifi: symbol("wifi")
            case .p2p: symbol("point.3.connected.trianglepath.dotted")
            case .bluetooth: rune
            }
        }
        .accessibilityLabel(kind.description)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: size, weight: weight))
    }

    private var rune: some View {
        let height = size * 1.05
        let line = size * (weight == .bold ? 0.16 : 0.14)
        return BluetoothRune()
            .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            .padding(line / 2)
            .frame(width: height / 2 + line, height: height + line)
    }
}

/// The Bluetooth rune: a spine, and two arrowheads on its right that cross it.
nonisolated struct BluetoothRune: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        path.move(to: point(0, 0.25))
        path.addLine(to: point(1, 0.75))
        path.addLine(to: point(0.5, 1))
        path.addLine(to: point(0.5, 0))
        path.addLine(to: point(1, 0.25))
        path.addLine(to: point(0, 0.75))
        return path
    }
}
