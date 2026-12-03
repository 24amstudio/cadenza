import AppKit
import SwiftUI

struct HostWorkspaceInspector: View {
    @Bindable var model: HostModel
    @State private var outputs: [AudioOutput] = []

    private var audioHub: RemoteAudioHub? { model.service?.publishedState.remoteAudio }
    private var crossover: RemoteAudioStreamConfig? { audioHub?.setup }

    var body: some View {
        Form {
            Section("Output") {
                Picker("Default output", selection: outputSelection) {
                    Text("System default").tag("")
                    ForEach(outputs, id: \.id) { output in
                        Text(output.name + (output.isDefault ? " · Current" : ""))
                            .tag(output.id)
                    }
                }
                .pickerStyle(.menu)
                Button("Output settings") { model.selectedSection = .output }
            }

            Section("Crossover Split") {
                LabeledContent(
                    "Frequency",
                    value: "\(Int(crossover?.crossoverHz ?? RemoteAudioStreamConfig.defaultCrossoverHz)) Hz")
                LabeledContent("Sub gain", value: gainText)
                LabeledContent("Phase", value: crossover?.phaseInvert == true ? "Inverted" : "Normal")
                Button("Configure crossover") { model.selectedSection = .output }
            }

            Section("Sing Mode") {
                SingControls(model: model)
                if let pause = model.energy.singPauseReason {
                    Label(pauseText(pause), systemImage: "thermometer.high")
                        .foregroundStyle(.orange)
                }
            }

            Section("Thermal HUD") {
                LabeledContent(
                    "Thermal state",
                    value: HostThermalLevel(ProcessInfo.processInfo.thermalState).wireName.capitalized)
                LabeledContent("Power budget", value: model.energy.budget.title)
                if let battery = HostPowerReader.status()?.batteryPercent {
                    LabeledContent("Battery", value: "\(battery)%")
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 250)
        .onAppear {
            AudioOutputs.refresh()
            outputs = AudioOutputs.current()
        }
    }

    private var outputSelection: Binding<String> {
        Binding(
            get: { AudioOutputs.defaultUID() ?? "" },
            set: { id in
                guard !id.isEmpty else { return }
                _ = AudioOutputs.select(id)
                outputs = AudioOutputs.current()
            })
    }

    private var gainText: String {
        (crossover?.subGainDb ?? 0).formatted(.number.precision(.fractionLength(1))) + " dB"
    }

    private func pauseText(_ reason: HostSingPauseReason) -> String {
        switch reason {
        case .thermalPressure: "Sing paused while the Mac cools down"
        case .lowPowerMode: "Sing paused in Low Power Mode"
        case .lowBattery: "Sing paused while battery is below 15%"
        }
    }
}
