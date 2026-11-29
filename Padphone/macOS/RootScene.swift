import SwiftUI

struct RootScene: Scene {
    private let testController = TestController.shared

    var body: some Scene {
        MenuBarExtra("Padphone", systemImage: "gamecontroller.fill") {
            ContentView(testController: testController)
        }
        .menuBarExtraStyle(.window)
    }
}
