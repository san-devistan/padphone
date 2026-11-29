import PadphoneCore
import SwiftUI

struct ContentView: View {
    let testController: TestController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Padphone")
                .font(.headline)
            Text("No phones connected")
                .foregroundStyle(.secondary)
            ProtocolBadge()
            Divider()
            DebugSection(testController: testController)
            Divider()
            Button("Quit Padphone") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 280)
    }
}

private struct DebugSection: View {
    @Bindable var testController: TestController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Debug")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("Identity", selection: $testController.identity) {
                Text("Pro Controller (057E:2009)").tag(ProControllerIdentity.proController)
                Text("NX2Apple only (raw HID)").tag(ProControllerIdentity.clone)
            }
            .labelsHidden()
            ForEach(testController.status, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Add test controller") { testController.add() }
                    .disabled(!testController.canAdd)
                Button("Remove") { testController.removeAll() }
                    .disabled(!testController.isActive)
            }
        }
    }
}

#Preview {
    ContentView(testController: .shared)
}
