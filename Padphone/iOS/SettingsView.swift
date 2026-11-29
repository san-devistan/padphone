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

                RumbleCheck(model: model)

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

/// Tells "this phone cannot buzz" from "no rumble arrives": a local test, and what came from the Mac and was played.
private struct RumbleCheck: View {
    let model: PadModel

    var body: some View {
        Section {
            LabeledContent("Haptics", value: model.haptics.status)
            LabeledContent("Rumbles received", value: "\(model.rumblesReceived)")
            if let r = model.lastRumble {
                LabeledContent("Last from the Mac", value: Self.describe(r))
            }
            if let level = model.haptics.lastLevel {
                LabeledContent("Last played", value: String(format: "intensity %.2f, sharpness %.2f", level.intensity, level.sharpness))
            }
            if let error = model.haptics.lastError {
                LabeledContent("Error", value: error)
            }
        } header: {
            Text("Rumble check")
        } footer: {
            Text("No buzz in a game: check Settings › Sounds & Haptics. Rumbles received stays at 0: the Mac sends none.")
        }
    }

    private static func describe(_ r: HDRumble) -> String {
        func side(_ s: HDRumbleSample) -> String {
            String(format: "%.0f Hz %.2f / %.0f Hz %.2f", s.lowFrequency, s.lowAmplitude, s.highFrequency, s.highAmplitude)
        }
        return "L \(side(r.left)) · R \(side(r.right))"
    }
}
