import SwiftUI

struct MaintenanceView: View {
    @State private var store = MaintenanceStore.shared
    @State private var confirmReset = false

    var body: some View {
        let hours = store.printHours
        Form {
            Section {
                LabeledContent("Print hours", value: hours.formatted(.number.precision(.fractionLength(1))))
                Stepper(value: $store.baseHours, in: 0...20_000, step: 10) {
                    LabeledContent("Hours before this iPad", value: Int(store.baseHours).formatted())
                }
            } footer: {
                Text("Counted from prints this iPad watched. Add the hours from the printer's screen (Settings, Device) if it printed before.")
            }
            Section("Tasks") {
                ForEach(store.items) { item in
                    MaintenanceRow(item: item, left: store.hoursLeft(item))
                }
            }
            Section {
                Button("Mark everything as done now", role: .destructive) { confirmReset = true }
            }
        }
        .formStyle(.grouped)
        .screenBackground()
        .navigationTitle("Maintenance")
        .confirmationDialog("Mark every task as done?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Mark all done", role: .destructive) { store.reset() }
        } message: {
            Text("Every countdown starts again from the current print hours, and intervals go back to the defaults.")
        }
    }
}

private struct MaintenanceRow: View {
    let item: MaintenanceStore.Item
    let left: Double
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(item.detail).font(.callout).foregroundStyle(.secondary)
            Stepper(value: Binding(get: { item.intervalHours },
                                   set: { MaintenanceStore.shared.setInterval(item.id, hours: $0) }),
                    in: 10...5000, step: 10) {
                LabeledContent("Every", value: "\(Int(item.intervalHours)) h")
            }
            if let on = item.doneOn {
                LabeledContent("Last done", value: on.formatted(date: .abbreviated, time: .omitted))
            }
            Button("Mark as done") { MaintenanceStore.shared.markDone(item.id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                    ProgressView(value: min(max(1 - left / item.intervalHours, 0), 1))
                        .tint(left <= 0 ? .orange : .accentColor)
                }
                Spacer(minLength: 12)
                Text(left <= 0 ? "Due" : "\(Int(left.rounded(.up))) h")
                    .monospacedDigit()
                    .foregroundStyle(left <= 0 ? .orange : .secondary)
            }
        }
    }
}
