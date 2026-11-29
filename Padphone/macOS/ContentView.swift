import PadphoneCore
import SwiftUI

struct ContentView: View {
    let hub: PhoneHub
    let testController: TestController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Padphone")
                    .font(.headline)
                Spacer()
                ServerBadge(state: hub.serverState)
            }
            PhoneList(hub: hub)
            Divider()
            IdentityPicker(hub: hub)
            AccessRow(hub: hub)
            Divider()
            DisclosureGroup("Debug") {
                DebugSection(testController: testController)
                    .padding(.top, 4)
            }
            .font(.callout)
            Divider()
            HStack {
                ProtocolBadge()
                Spacer()
                Button("Test controllers…") {
                    openWindow(id: ControllerTestView.windowID)
                    NSApplication.shared.activate()
                }
                Button("Quit Padphone") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
        .padding()
        .frame(width: 340)
    }
}

private struct ServerBadge: View {
    let state: PadphoneServer.State

    var body: some View {
        switch state {
        case .starting:
            Label("Starting", systemImage: "circle.dotted").foregroundStyle(.secondary)
        case let .ready(port):
            Label("Listening on \(String(port))", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.secondary)
        case let .failed(reason):
            Label("Not listening: \(reason)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

private struct PhoneList: View {
    let hub: PhoneHub

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hub.rows.isEmpty {
                Text("No phones yet. Open Padphone on an iPhone on this Wi-Fi network.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(hub.rows) { row in
                PhoneRow(row: row, hub: hub)
            }
        }
    }
}

private struct PhoneRow: View {
    let row: PhoneHub.Row
    let hub: PhoneHub

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "iphone.gen3")
                .font(.title2)
                .foregroundStyle(row.isConnected ? Color.accentColor : .secondary)
                .overlay(alignment: .bottomTrailing) {
                    if row.isConnected, let link = row.link {
                        LinkIcon(kind: link, size: 8, weight: .bold)
                            .frame(width: 10, height: 10)
                            .padding(2)
                            .background(Circle().fill(.background))
                            .offset(x: 5, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            switch row.approval {
            case .pending:
                Button("Allow") { hub.allow(row.id) }
                    .buttonStyle(.borderedProminent)
                Button("Deny") { hub.deny(row.id) }
            case .denied:
                Button("Allow") { hub.allow(row.id) }
            case .allowed:
                Button("Disconnect") { hub.disconnect(row.id) }
            }
        }
    }

    private var detail: String {
        switch row.approval {
        case .pending: return "Waiting for approval"
        case .denied: return "Denied"
        case .allowed: break
        }
        guard row.isConnected else { return "Away, keeping slot \(row.slot ?? 0)" }
        var parts = [row.player > 0 ? "Player \(row.player)" : "No player yet"]
        if !row.hasController { parts.append("no controller") }
        parts.append(row.link?.description ?? "no link")
        parts.append(LinkReadout.roundTrip(ms: row.roundTripMs))
        parts.append(row.lossPercent.map { String(format: "%.0f%% loss", $0) } ?? "–% loss")
        return parts.joined(separator: " · ")
    }
}

private struct IdentityPicker: View {
    @Bindable var hub: PhoneHub

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Phones appear as", selection: $hub.identity) {
                Text("Pro Controller").tag(ProControllerIdentity.proController)
                Text("Separate motion per phone (raw HID)").tag(ProControllerIdentity.clone)
            }
            Text(hub.identity == .proController
                 ? "Every Mac game sees it. On macOS 26, apps that read raw HID get motion from the first phone only."
                 : "Only apps that read raw HID see it, each phone with its own motion: for two or more phones on macOS 26.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AccessRow: View {
    let hub: PhoneHub

    var body: some View {
        switch hub.access {
        case .granted where hub.controllerError == nil:
            Label("Allowed to create controllers", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Label(ControllerAccess.instruction, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = hub.controllerError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Open Privacy & Security") { hub.openAccessSettings() }
            }
        }
    }
}

private struct DebugSection: View {
    @Bindable var testController: TestController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Test identity", selection: $testController.identity) {
                Text("Pro Controller (057E:2009)").tag(ProControllerIdentity.proController)
                Text("Separate motion per phone (raw HID)").tag(ProControllerIdentity.clone)
            }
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
    ContentView(hub: .shared, testController: .shared)
}
