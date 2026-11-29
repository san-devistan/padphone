import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Padphone")
                .font(.headline)
            Text("No phones connected")
                .foregroundStyle(.secondary)
            ProtocolBadge()
            Divider()
            Button("Quit Padphone") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 240)
    }
}

#Preview {
    ContentView()
}
