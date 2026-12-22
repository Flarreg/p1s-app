import Foundation
import Observation

/// Print-hour based upkeep for the P1S, following Bambu's maintenance wiki:
/// each item has an interval in print hours and remembers the hour count when
/// it was last done. Print hours come from this iPad's print history, so jobs
/// run while it wasn't watching aren't counted; the base offset lets someone
/// add the hours the printer screen shows.
@MainActor
@Observable
final class MaintenanceStore {
    static let shared = MaintenanceStore()

    struct Item: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var detail: String
        var intervalHours: Double
        var doneAtHours: Double
        var doneOn: Date?
    }

    private struct Stored: Codable {
        var items: [Item]
        var baseHours: Double
    }

    private static let key = "maintenance.v1"

    private(set) var items: [Item]
    /// Hours printed before this iPad kept a history.
    var baseHours: Double {
        didSet { save() }
    }

    static let defaults: [Item] = [
        .init(id: "rods", title: "Clean and oil the carbon rods",
              detail: "Wipe the X and Y rods with a dry cloth, then a thin coat of the supplied oil.",
              intervalHours: 200, doneAtHours: 0),
        .init(id: "screws", title: "Grease the Z lead screws",
              detail: "Clean off the old grease and add a little of the supplied lubricant.",
              intervalHours: 200, doneAtHours: 0),
        .init(id: "nozzle", title: "Check the nozzle and hotend",
              detail: "Look for wear, clogs and leaks around the heater block.",
              intervalHours: 200, doneAtHours: 0),
        .init(id: "gears", title: "Clean the extruder gears",
              detail: "Brush out filament dust from the drive gears.",
              intervalHours: 200, doneAtHours: 0),
        .init(id: "belts", title: "Check belt tension",
              detail: "Run the belt tension routine from the printer's screen.",
              intervalHours: 500, doneAtHours: 0),
        .init(id: "filter", title: "Replace the carbon filter",
              detail: "Matters most when you print ABS or ASA.",
              intervalHours: 720, doneAtHours: 0),
        .init(id: "feeders", title: "Clean the AMS feeders",
              detail: "Clear dust from the feeder rollers and the PTFE tubes.",
              intervalHours: 500, doneAtHours: 0),
        .init(id: "fans", title: "Clean the fans",
              detail: "Blow out the part fan, aux fan and chamber fan.",
              intervalHours: 500, doneAtHours: 0),
    ]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            // Keep saved items and add any new defaults from an app update.
            var merged = stored.items
            for item in Self.defaults where !merged.contains(where: { $0.id == item.id }) {
                merged.append(item)
            }
            items = merged
            baseHours = stored.baseHours
        } else {
            items = Self.defaults
            baseHours = 0
        }
    }

    /// Total print hours known to the app.
    var printHours: Double {
        let seconds = PrintHistory.shared.entries.reduce(0.0) { sum, e in
            guard let d = e.duration, d.isFinite, d > 0, d < 14 * 86_400 else { return sum }
            return sum + d
        }
        return baseHours + seconds / 3600
    }

    func hoursLeft(_ item: Item) -> Double {
        item.intervalHours - (printHours - item.doneAtHours)
    }

    var dueCount: Int { items.filter { hoursLeft($0) <= 0 }.count }

    func markDone(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].doneAtHours = printHours
        items[i].doneOn = .now
        save()
    }

    /// Puts a task's last-done point back, for Undo.
    func restoreDone(_ id: String, atHours: Double, on: Date?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].doneAtHours = atHours
        items[i].doneOn = on
        save()
    }

    func setInterval(_ id: String, hours: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }), hours >= 10 else { return }
        items[i].intervalHours = hours
        save()
    }

    func reset() {
        let now = printHours
        items = Self.defaults.map { item in
            var done = item
            done.doneAtHours = now
            done.doneOn = .now
            return done
        }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Stored(items: items, baseHours: baseHours)) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
