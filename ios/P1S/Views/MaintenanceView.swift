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
            MaintenanceMoves()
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
    @Environment(UndoHistory.self) private var history
    @Environment(PrinterModel.self) private var model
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
            Button("Mark as done") { markDone() }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                    ProgressView(value: min(max(1 - left / item.intervalHours, 0), 1))
                        .tint(left <= 0 ? .orange : Color.appAccent)
                }
                Spacer(minLength: 12)
                Text(left <= 0 ? "Due" : "\(Int(left.rounded(.up))) h")
                    .monospacedDigit()
                    .foregroundStyle(left <= 0 ? .orange : .secondary)
            }
        }
    }

    /// Marked done by mistake is one tap back, from the banner's Undo.
    private func markDone() {
        let store = MaintenanceStore.shared
        let id = item.id
        let before = (item.doneAtHours, item.doneOn)
        store.markDone(id)
        history.record("Mark \(item.title) done",
                       undo: { store.restoreDone(id, atHours: before.0, on: before.1) },
                       redo: { store.markDone(id) })
        model.show(text: "\(item.title): marked done", isError: false, undo: history)
    }
}


/// Moves that help with the jobs above. Each asks first and needs the
/// printer homed and idle.
private struct MaintenanceMoves: View {
    @Environment(PrinterModel.self) private var model
    @State private var pending: Move?

    struct Move: Identifiable {
        let id: String
        let title: String
        let detail: String
        let run: (PrinterSession) async throws -> CommandResult
    }

    private var ready: Bool { model.isConnected && model.homed && model.status?.jobActive != true }

    private var moves: [Move] {
        let t = printerTravel()
        let w = t.xMax, d = t.yMax
        return [
            Move(id: "front", title: "Toolhead to the front",
                 detail: "Brings the toolhead to the front middle, for a nozzle swap or cleaning the hotend.") {
                try await $0.moveTo(x: w / 2, y: 20, z: nil, feedMmMin: 3000)
            },
            Move(id: "bed", title: "Lower the bed",
                 detail: "Drops the bed to 200 mm so you can reach the plate and the lead screws.") {
                try await $0.moveTo(x: nil, y: nil, z: 200, feedMmMin: 600)
            },
            Move(id: "rods", title: "Spread the oil on the rods",
                 detail: "Runs the toolhead slowly round the edge of its travel three times, after you've oiled the rods.") {
                let m: Float = 10
                let loop = [BedPoint(x: m, y: m), BedPoint(x: w - m, y: m), BedPoint(x: w - m, y: d - m), BedPoint(x: m, y: d - m)]
                let path = loop + loop + loop + [loop[0]]
                return try await $0.tracePath(points: path, liftMm: 0, feedMmMin: 1800)
            },
            Move(id: "screws", title: "Spread the grease on the lead screws",
                 detail: "Moves the bed slowly down to 200 mm and back up to 20 mm, after you've greased the screws.") { s in
                _ = try await s.moveTo(x: nil, y: nil, z: 200, feedMmMin: 480)
                return try await s.moveTo(x: nil, y: nil, z: 20, feedMmMin: 480)
            },
        ]
    }

    var body: some View {
        Section {
            ForEach(moves) { m in
                Button { pending = m } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title)
                        Text(m.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!ready || model.commandStates["maintenance.move"] == .sending)
            }
            CommandStatus(key: "maintenance.move", idle: ready ? nil : (model.homed ? "Off while a print is loaded or the printer isn't connected." : "Home the printer on Controls first."))
        } header: {
            Text("Maintenance moves")
        }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("Start") {
                if let m = pending {
                    model.perform(m.title, key: "maintenance.move", then: { model.forgetToolhead() }, m.run)
                }
                pending = nil
            }
        } message: {
            Text((pending?.detail ?? "") + " Keep hands out while it moves.")
        }
    }
}
