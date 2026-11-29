import SwiftUI

struct RootScene: Scene {
    private let model = PadModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
