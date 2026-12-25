import Foundation
import Observation

/// The app's own count of filament left on each loaded roll.
///
/// A roll starts at the "new roll" weight from Settings when a different
/// filament shows up in a slot (or at the printer's own reading, for Bambu
/// rolls with a tag). Each print started from this app takes off the
/// grams its slicer listed per filament: all of it when the print
/// finishes, the share printed when it fails or is cancelled. Prints
/// started from Bambu Studio or Handy aren't counted, because the app
/// can't see their per-filament weights. Rolls that report their own
/// level (Bambu rolls with a tag) follow the printer's figure instead.
@MainActor
@Observable
final class SpoolStore {
    static let shared = SpoolStore()

    struct Spool: Codable, Equatable, Identifiable {
        /// Tray index: AMS unit × 4 + slot, 254 for the external spool.
        var tray: UInt32
        var material: String
        var colorHex: String
        var name: String?
        var fullGrams: Double
        var gramsLeft: Double
        /// True until the person sets the weight or a print is counted, so
        /// the screen can say the starting weight was a guess.
        var guessed: Bool
        var id: UInt32 { tray }
    }

    private struct Pending: Codable {
        var noted: Date
        var grams: [UInt32: Double]
    }

    private struct Stored: Codable {
        var spools: [Spool]
        var pending: Pending?
    }

    private(set) var spools: [Spool] = []
    @ObservationIgnored private var pending: Pending?

    private static let key = "spools.v1"

    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        spools = stored.spools
        pending = stored.pending
    }

    var enabled: Bool { SettingsRegistry.bool(SettingKey.spoolTracking) }

    /// Matches the rolls to what's loaded now. Called on each new status.
    func sync(_ status: StatusSnapshot?) {
        guard enabled, let s = status, s.hasData else { return }
        var trays = s.ams.flatMap(\.trays)
        if let ext = s.externalSpool { trays.append(ext) }
        var changed = false
        for t in trays where t.loaded {
            let material = t.material ?? "Filament"
            let hex = (t.colorHex ?? "").uppercased()
            if let i = spools.firstIndex(where: { $0.tray == t.index }) {
                if spools[i].material == material && spools[i].colorHex == hex {
                    // Bambu rolls with a tag report what's left themselves;
                    // that beats this app's count, so follow it.
                    if let pct = t.remainingPercent {
                        let g = spools[i].fullGrams * Double(pct) / 100
                        if abs(g - spools[i].gramsLeft) >= 1 {
                            spools[i].gramsLeft = g
                            spools[i].guessed = false
                            changed = true
                        }
                    }
                    continue
                }
                spools.remove(at: i)
            }
            let full = SettingsRegistry.double(SettingKey.spoolRollGrams)
            let left = t.remainingPercent.map { full * Double($0) / 100 } ?? full
            spools.append(Spool(tray: t.index, material: material, colorHex: hex, name: t.name,
                                fullGrams: full, gramsLeft: left, guessed: t.remainingPercent == nil))
            changed = true
        }
        if changed {
            spools.sort { $0.tray < $1.tray }
            save()
        }
    }

    func spool(for tray: UInt32) -> Spool? { spools.first { $0.tray == tray } }

    /// The person's own count for a roll.
    func set(tray: UInt32, gramsLeft: Double, fullGrams: Double? = nil) {
        guard let i = spools.firstIndex(where: { $0.tray == tray }) else { return }
        if let fullGrams { spools[i].fullGrams = max(1, fullGrams) }
        spools[i].gramsLeft = min(max(0, gramsLeft), spools[i].fullGrams)
        spools[i].guessed = false
        save()
    }

    /// A fresh roll in this slot.
    func refill(tray: UInt32) {
        guard let i = spools.firstIndex(where: { $0.tray == tray }) else { return }
        spools[i].gramsLeft = spools[i].fullGrams
        spools[i].guessed = false
        save()
    }

    /// A print started from this app: grams per tray, from its slicer.
    func noteStart(grams: [UInt32: Double]) {
        guard enabled else { return }
        let clean = grams.filter { $0.value.isFinite && $0.value > 0 }
        pending = clean.isEmpty ? nil : Pending(noted: Date(), grams: clean)
        save()
    }

    /// A job ended. `share` is how much of it printed, 0 to 1.
    func noteEnd(share: Double) {
        guard let p = pending else { return }
        pending = nil
        // A start noted more than two days ago belongs to a job the app
        // never saw end.
        if Date().timeIntervalSince(p.noted) < 2 * 86_400 {
            let s = min(max(share.isFinite ? share : 0, 0), 1)
            // Spoolman, when it's on, gets the same grams per slot.
            SpoolmanSync.shared.record(p.grams.mapValues { $0 * s })
        }
        if enabled, Date().timeIntervalSince(p.noted) < 2 * 86_400 {
            let s = min(max(share.isFinite ? share : 0, 0), 1)
            for (tray, g) in p.grams {
                guard let i = spools.firstIndex(where: { $0.tray == tray }) else { continue }
                spools[i].gramsLeft = max(0, spools[i].gramsLeft - g * s)
                spools[i].guessed = false
            }
        }
        save()
    }

    func label(_ s: Spool) -> String {
        let slot = s.tray == 254 ? "External spool" : "AMS slot \(s.tray % 4 + 1)"
        return "\(slot), \(s.name ?? s.material)"
    }

    /// For the alerts.
    var levels: [SpoolLevel] {
        guard enabled else { return [] }
        let low = SettingsRegistry.double(SettingKey.spoolLowGrams)
        return spools.map { SpoolLevel(tray: $0.tray, label: label($0), gramsLeft: $0.gramsLeft, lowGrams: low) }
    }

    func forgetAll() {
        spools = []
        pending = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Stored(spools: spools, pending: pending)) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// What a print costs, from Settings › Filament and cost.
enum PrintCost {
    static var enabled: Bool { SettingsRegistry.bool(SettingKey.costShow) }

    /// Filament plus electricity, or nil when there's nothing to price.
    static func estimate(grams: Double?, minutes: UInt32?) -> Double? {
        guard enabled else { return nil }
        var total = 0.0
        var any = false
        if let g = grams, g.isFinite, g > 0 {
            total += g / 1000 * SettingsRegistry.double(SettingKey.costPerKg)
            any = true
        }
        let kWhPrice = SettingsRegistry.double(SettingKey.powerPrice)
        if let m = minutes, kWhPrice > 0 {
            total += Double(m) / 60 * SettingsRegistry.double(SettingKey.powerWatts) / 1000 * kWhPrice
            any = true
        }
        return any ? total : nil
    }

    static func text(_ value: Double) -> String {
        value.formatted(.currency(code: Locale.current.currency?.identifier ?? "USD"))
    }
}
