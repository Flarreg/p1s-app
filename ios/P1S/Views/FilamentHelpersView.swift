import SwiftUI

/// Filament jobs that take a few steps: purging old colour out of the
/// nozzle, and a cold pull to clean it.
struct FilamentHelpersView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var purgeLength = 50
    @State private var coldPullStep = 0
    /// Set once a helper here has heated the nozzle, so closing asks
    /// whether to leave it hot.
    @State private var heatedHere = false
    @State private var confirmLeaveHot = false

    private var nozzle: Float? { model.status?.nozzleTemp }
    private var busy: Bool { model.status?.jobActive ?? false }
    private var hot: Bool { (nozzle ?? 0) >= 190 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Nozzle now", value: Format.temp(nozzle))
                        .monospacedDigit()
                }
                purge
                coldPull
            }
            .formStyle(.grouped)
            .screenBackground()
            .navigationTitle("Filament helpers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if heatedHere, (model.status?.nozzleTarget ?? 0) > 0, !busy {
                            confirmLeaveHot = true
                        } else {
                            dismiss()
                        }
                    }
                }
            }
            .disabled(!model.isConnected || busy)
            // A nozzle left at 482 °F with nobody watching it: the printer
            // doesn't reliably turn it off by itself.
            .confirmationDialog("Leave the nozzle at \(Format.temp(model.status?.nozzleTarget))?",
                                isPresented: $confirmLeaveHot, titleVisibility: .visible) {
                Button("Turn the heater off") {
                    model.perform("Heater off", key: "purge") { try await $0.setNozzleTemp(celsius: 0) }
                    dismiss()
                }
                Button("Keep it hot") { dismiss() }
            } message: {
                Text("It stays this hot until you turn it off.")
            }
            .interactiveDismissDisabled(heatedHere && (model.status?.nozzleTarget ?? 0) > 0)
        }
    }

    private var purge: some View {
        Section {
            Picker("Amount", selection: $purgeLength) {
                Text("20 mm").tag(20)
                Text("50 mm").tag(50)
                Text("100 mm").tag(100)
            }
            .pickerStyle(.segmented)
                    .controlSize(.large)
            if hot {
                Button {
                    let total = purgeLength
                    model.perform("Purge \(total) mm", key: "purge") { s in
                        // The printer takes at most 50 mm per extrude command.
                        var left = Float(total)
                        var last: CommandResult = .sent
                        while left > 0 {
                            let chunk = min(left, 50)
                            last = try await s.extrude(millimetres: chunk)
                            left -= chunk
                        }
                        return last
                    }
                } label: {
                    Label("Purge \(purgeLength) mm", systemImage: "arrow.down.to.line")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.commandStates["purge"] == .sending)
            } else {
                // Cold, the next step is heating, so that's the button.
                Button {
                    heatedHere = true
                    model.perform("Heat for a purge", key: "purge") { try await $0.setNozzleTemp(celsius: 220) }
                } label: {
                    Label("Heat the nozzle to \(Format.temp(220))", systemImage: "flame")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.commandStates["purge"] == .sending)
            }
            CommandStatus(key: "purge", idle: hot ? nil : "Purging needs the filament fully melted, so the nozzle has to be at \(Format.temp(190)) or more. Feed on the Controls page works from \(Format.temp(170)), the printer's own limit, for small moves.")
        } header: {
            Text("Purge")
        } footer: {
            Text("Pushes filament through to clear the last color. Catch it with tweezers at the back of the toolhead; it comes out of the nozzle, not the chute.")
        }
    }

    private var coldPull: some View {
        Section {
            ColdPullStep(n: 1, current: coldPullStep, title: "Heat to \(Format.temp(250))",
                         detail: "Hot enough to soften what's stuck inside, for PLA or a cleaning filament.") {
                heatedHere = true
                    model.perform("Heat for a cold pull", key: "coldpull") { try await $0.setNozzleTemp(celsius: 250) }
                coldPullStep = 1
            }
            ColdPullStep(n: 2, current: coldPullStep, title: "Push filament through by hand",
                         detail: "Unload from the AMS, take the tube off the top of the toolhead and push filament in until it comes out of the nozzle.") {
                coldPullStep = 2
            }
            ColdPullStep(n: 3, current: coldPullStep, title: "Cool to \(Format.temp(90))",
                         detail: "The filament sets inside the nozzle, holding on to the dirt.") {
                model.perform("Cool for a cold pull", key: "coldpull") { try await $0.setNozzleTemp(celsius: 90) }
                coldPullStep = 3
            }
            if coldPullStep >= 3 {
                let ready = (nozzle ?? 999) <= 95
                Label(ready ? "At \(Format.temp(nozzle)). Pull the filament out firmly in one go." : "Cooling, at \(Format.temp(nozzle)). Wait for \(Format.temp(95)) or less.",
                      systemImage: ready ? "hand.raised" : "hourglass")
                    .foregroundStyle(ready ? .green : .secondary)
                Button("Done, turn the heater off") {
                    model.perform("Heater off", key: "coldpull") { try await $0.setNozzleTemp(celsius: 0) }
                    coldPullStep = 0
                    heatedHere = false
                }
            }
            CommandStatus(key: "coldpull")
        } header: {
            Text("Cold pull")
        } footer: {
            Text("Cleans a partial clog. The tip of what you pull out shows the inside of the nozzle: repeat until it comes out clean.")
        }
    }
}

private struct ColdPullStep: View {
    let n: Int
    let current: Int
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: current >= n ? "checkmark.circle.fill" : "\(n).circle")
                    .foregroundStyle(current >= n ? .green : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color(uiColor: .label))
                    Text(detail).font(.subheadline).foregroundStyle(Color(uiColor: .secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .multilineTextAlignment(.leading)
        .disabled(current < n - 1)
    }
}
