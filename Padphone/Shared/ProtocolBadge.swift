import PadphoneCore
import SwiftUI

struct ProtocolBadge: View {
    var body: some View {
        Text("Protocol v\(PadphoneProtocol.version)")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
