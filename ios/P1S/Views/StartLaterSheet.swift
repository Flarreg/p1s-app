import SwiftUI

/// Pick a time for a print to start. Says plainly what it needs: the app
/// open and the iPad charging, with a clear plate.
struct StartLaterSheet: View {
    let data: Data
    let name: String
    let request: PrintRequest
    let scheduled: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date().addingTimeInterval(3600)
    @State private var plateClear = false
    @State private var problem: String?

    /// The chosen clock time today, or tomorrow if that's already past.
    private var startAt: Date {
        let cal = Calendar.current
        let parts = cal.dateComponents([.hour, .minute], from: time)
        guard let today = cal.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: Date()) else { return time }
        return today > Date() ? today : cal.date(byAdding: .day, value: 1, to: today) ?? today
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Start at", selection: $time, displayedComponents: .hourAndMinute)
                    LabeledContent("Starts", value: startAt.formatted(.dateTime.weekday(.wide).hour().minute()))
                }
                Section {
                    Toggle("The plate is clear, and nothing will be put on it before then", isOn: $plateClear)
                } footer: {
                    Text("The printer heats up and starts with nobody there, so check the plate now.")
                }
                Section {
                    Label("Keep this app open and the iPad charging. The screen stays on until the start.", systemImage: "ipad.landscape")
                    Label("If the app is closed or the iPad sleeps, the print won't start, and the app tells you next time it opens.", systemImage: "moon.zzz")
                    Label("At the start time it checks the printer is idle and answering, the bed is cool and there's no warning. It doesn't start more than 2 minutes late.", systemImage: "checkmark.shield")
                } header: {
                    Text("How it works")
                }
                if let problem {
                    Text(problem).foregroundStyle(Color.statusRed)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Start later")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set start time") { Task { await set() } }
                        .disabled(!plateClear)
                }
            }
        }
    }

    private func set() async {
        // The same warning check as printing now, while you're here to answer.
        guard await AlertCenter.shared.clearToPrint() else { return }
        if let why = StartLater.shared.schedule(data: data, name: name, request: request, at: startAt) {
            problem = why
            return
        }
        dismiss()
        scheduled()
    }
}
