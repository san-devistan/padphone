import SwiftUI

/// The Macs running Padphone on this network. The last one connects by itself.
struct ConnectScreen: View {
    let model: PadModel

    var body: some View {
        HStack(alignment: .center, spacing: 40) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                Text("Padphone")
                    .font(.largeTitle.bold())
                Text("Pick your Mac. Padphone must be running in its menu bar, on the same Wi-Fi.")
                    .foregroundStyle(.secondary)
                if let notice = model.notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                Button {
                    model.showsSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .padding(.top, 6)
                ProtocolBadge()
            }
            .frame(maxWidth: 300, alignment: .leading)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(model.macs) { mac in
                        Button {
                            model.connect(to: mac)
                        } label: {
                            HStack {
                                Image(systemName: "laptopcomputer")
                                Text(mac.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .padding()
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(model.macs.isEmpty ? "Looking for Macs…" : "Still looking…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 30)
            }
            .frame(maxWidth: 360)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).ignoresSafeArea())
    }
}
