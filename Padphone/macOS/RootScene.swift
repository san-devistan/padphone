import SwiftUI

struct RootScene: Scene {
    // Both start at launch, not when the menu first opens.
    private let hub = PhoneHub.shared
    private let testController = TestController.shared

    var body: some Scene {
        MenuBarExtra("Padphone", systemImage: "gamecontroller.fill") {
            ContentView(hub: hub, testController: testController)
        }
        .menuBarExtraStyle(.window)

        Window("Test Controllers", id: ControllerTestView.windowID) {
            ControllerTestView()
        }
        .windowResizability(.contentSize)
        // `-padphoneShowControllerTest YES` opens it at launch, for recordings.
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: "padphoneShowControllerTest") ? .presented : .suppressed)
    }
}
