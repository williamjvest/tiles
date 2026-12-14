import CameraCore
import SwiftUI

/// Opens the camera's timecode settings in a window (`TimecodeSettingsView`), as `AFSettingsTile` does.
struct TimecodeSettingsTile: View {
    let camera: CameraController
    @Environment(\.presentTileSheet) private var presentTileSheet

    var body: some View {
        let has = camera.state.timecodeSettings?.isEmpty == false
        Tile(tint: camera.slot.tint, isEnabled: has) {
            Button { presentTileSheet(.tcSettings(camera.id)) } label: {
                WindowButtonLabel(title: "TC Settings")
            }
            .buttonStyle(.plain)
            .disabled(!camera.state.connection.isControllable || !has)
        }
    }
}

/// Timecode configuration where the camera exposes it (ALEXA Mini: Free/Rec run, mode, regen source,
/// connector mode, drop-frame, and ±20 frame offset). Locked while rolling.
struct TimecodeSettingsView: View {
    let camera: CameraController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let state = camera.state
        let tc = state.timecodeSettings
        let controllable = state.connection.isControllable
        NavigationStack {
            Form {
                if let freeRun = tc?.freeRun {
                    Section {
                        Picker("Run Mode", selection: Binding(get: { freeRun.shown },
                                                              set: { camera.send(.setTimecodeFreeRun($0)) })) {
                            Text("Free Run").tag(true)
                            Text("Rec Run").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .disabled(!controllable || !freeRun.isWritable)
                    } header: {
                        Text("Run Mode")
                    }
                }

                if tc?.mode != nil || tc?.regenSource != nil || tc?.connectorMode != nil {
                    Section {
                        if let mode = tc?.mode {
                            picker("Mode", mode) { .setTimecodeMode($0) }
                        }
                        if let regen = tc?.regenSource {
                            picker("Regen Source", regen) { .setTimecodeRegenSource($0) }
                        }
                        if let connector = tc?.connectorMode {
                            picker("Connector", connector) { .setTimecodeConnectorMode($0) }
                        }
                    } header: {
                        Text("Mode & Sync")
                    }
                }

                if tc?.dropFrame != nil || tc?.offset != nil {
                    Section {
                        if let drop = tc?.dropFrame {
                            Toggle("Drop-Frame", isOn: Binding(get: { drop.shown },
                                                               set: { camera.send(.setTimecodeDropFrame($0)) }))
                                .disabled(!controllable || !drop.isWritable)
                        }
                        if let offset = tc?.offset {
                            let low = offset.options.first ?? -20
                            let high = offset.options.last ?? 20
                            let live = controllable && offset.isWritable
                            HStack {
                                Text("Offset")
                                Spacer()
                                Text(Self.offsetLabel(offset.shown))
                                    .font(.body.monospacedDigit())
                                    .foregroundStyle(live ? Theme.text : Theme.secondaryText)
                                Stepper("", value: Binding(get: { offset.shown },
                                                           set: { camera.send(.setTimecodeOffset($0)) }),
                                        in: low...high)
                                    .labelsHidden()
                                    .disabled(!live)
                                    .accessibilityLabel("Timecode offset")
                                    .accessibilityValue(Self.offsetLabel(offset.shown))
                            }
                        }
                    } footer: {
                        if state.recording.state == .recording {
                            FooterText("Timecode settings are locked while recording.")
                        } else if let drop = tc?.dropFrame, !drop.isWritable {
                            FooterText("Drop-frame is only available at 29.97 or 59.94 fps.")
                        }
                    }
                }

                if tc?.canSetTimecode == true {
                    Section {
                        Button("Set to Camera Time") {
                            camera.send(.setTimecodeToCameraTime)
                        }
                        .disabled(!controllable || state.recording.state == .recording)
                    } footer: {
                        FooterText("Sets timecode to the camera's internal clock (Preset / Free Run).")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Timecode Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func picker(_ title: String, _ choice: Choice<String>,
                        command: @escaping (String) -> CameraCommand) -> some View {
        Picker(title, selection: Binding(get: { choice.shown }, set: { camera.send(command($0)) })) {
            ForEach(choice.options, id: \.self) { Text($0).tag($0) }
        }
        .disabled(!camera.state.connection.isControllable || !choice.isWritable)
    }

    static func offsetLabel(_ frames: Int) -> String {
        let sign = frames > 0 ? "+" : ""
        let unit = abs(frames) == 1 ? "frame" : "frames"
        return "\(sign)\(frames) \(unit)"
    }
}
