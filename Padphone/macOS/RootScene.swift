import SwiftUI

struct RootScene: Scene {
    var body: some Scene {
        MenuBarExtra("Padphone", systemImage: "gamecontroller.fill") {
            ContentView()
        }
        .menuBarExtraStyle(.window)
    }
}
