import PadphoneCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: PadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Connection") {
                        HStack(spacing: 6) {
                            if let link = model.linkKind {
                                LinkIcon(kind: link, size: 15)
                            }
                            Text(LinkReadout.connection(model.linkKind, roundTripMs: model.roundTripMs))
                                .monospacedDigit()
                        }
                    }
                }

                Section {
                    TextField("Name", text: $model.name)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("This iPhone")
                } footer: {
                    Text("The name the Mac shows when you approve this iPhone.")
                }

                Section("Controller") {
                    Toggle("Gyro", isOn: $model.gyro)
                    LabeledContent("Rumble") {
                        HStack {
                            Slider(value: $model.rumbleStrength, in: 0...RumbleRenderer.maxStrength)
                                .frame(maxWidth: 220)
                            Text(model.rumbleStrength, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .frame(width: 48, alignment: .trailing)
                        }
                    }
                    Toggle("Button haptics", isOn: $model.buttonHaptics)
                    if model.buttonHaptics {
                        LabeledContent("Button tap") {
                            Picker("Button tap", selection: $model.buttonHapticsStrength) {
                                Text("Light").tag(ButtonHaptics.Strength.light)
                                Text("Medium").tag(ButtonHaptics.Strength.medium)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 220)
                        }
                    }
                    LabeledContent("Layout size") {
                        Picker("Layout size", selection: $model.layoutSize) {
                            Text("Small").tag(ControllerLayout.Size.small)
                            Text("Medium").tag(ControllerLayout.Size.medium)
                            Text("Large").tag(ControllerLayout.Size.large)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    }
                    Toggle("Left-handed: swap the sticks' sides", isOn: $model.leftHanded)
                }

                if let mac = model.mac {
                    Section {
                        Button("Disconnect from \(mac.name)", role: .destructive) {
                            model.leave()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
