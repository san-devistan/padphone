import SwiftUI

/// Full screen, landscape only (Info.plist), no status bar or home indicator, and edge swipes go to the controller first.
struct ContentView: View {
    @Bindable var model: PadModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.mac != nil {
                ControllerScreen(model: model)
            } else {
                ConnectScreen(model: model)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.showsSettings) {
            SettingsView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
        .onAppear(perform: DebugOrientation.apply)
    }
}

/// Debug: `-padphoneOrientation landscapeLeft` (or `landscapeRight`) turns the picture that way, for screenshots in a
/// Simulator, which cannot be rotated without its app.
private enum DebugOrientation {
    static func apply() {
        guard let name = UserDefaults.standard.string(forKey: "padphoneOrientation") else { return }
        let mask: UIInterfaceOrientationMask = name == "landscapeLeft" ? .landscapeLeft : .landscapeRight
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }
}
