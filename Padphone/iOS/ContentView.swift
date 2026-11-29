import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "gamecontroller.fill")
                .font(.largeTitle)
            Text("Padphone")
                .font(.title)
            ProtocolBadge()
        }
    }
}

#Preview {
    ContentView()
}
