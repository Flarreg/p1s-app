import SwiftUI

/// The rows of a settings page drawn from `SettingsRegistry`: grouped by
/// heading, advanced ones under a disclosure, each with its explanation in
/// an info popover, Reset in its menu, and a warning before a risky value.
struct RegistrySettingsPage<Extra: View>: View {
    let page: SettingsPage
    /// Live sections a page adds after its settings (the spool list, …).
    var extra: Extra
    @State private var showAdvanced = false
    @State private var confirmReset = false
    /// Bumped on reset so rows read their defaults again.
    @State private var revision = 0

    var body: some View {
        let defs = SettingsRegistry.on(page)
        let groups = orderedGroups(defs.filter { !$0.advanced })
        let advanced = defs.filter(\.advanced)
        Form {
            ForEach(groups, id: \.self) { group in
                Section(group) {
                    ForEach(defs.filter { !$0.advanced && $0.group == group }) { SettingRow(def: $0) }
                }
            }
            extra
            if !advanced.isEmpty {
                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        ForEach(advanced) { SettingRow(def: $0).modifier(RequiresSwitch(key: $0.requires)) }
                    }
                }
            }
            // Only offered once something on the page has been changed.
            if !defs.allSatisfy(SettingsRegistry.isDefault) {
                Section {
                    Button("Reset \(page.title) settings", role: .destructive) { confirmReset = true }
                }
            }
        }
        .id(revision)
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle(page.title)
        .confirmationDialog("Put every \(page.title) setting back to its default?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                SettingsRegistry.reset(defs)
                revision += 1
            }
        }
    }

    init(page: SettingsPage, @ViewBuilder extra: () -> Extra) {
        self.page = page
        self.extra = extra()
    }

    private func orderedGroups(_ defs: [SettingDef]) -> [String] {
        var seen: [String] = []
        for d in defs where !seen.contains(d.group) { seen.append(d.group) }
        return seen
    }
}

extension RegistrySettingsPage where Extra == EmptyView {
    init(page: SettingsPage) {
        self.init(page: page) { EmptyView() }
    }
}

/// A page's registry settings as sections, for pages that mix them with
/// their own controls (Appearance).
struct RegistryGroups: View {
    let page: SettingsPage
    @State private var showAdvanced = false

    var body: some View {
        let defs = SettingsRegistry.on(page)
        let basic = defs.filter { !$0.advanced }
        let advanced = defs.filter(\.advanced)
        ForEach(Self.groups(basic), id: \.self) { group in
            Section(group) {
                ForEach(basic.filter { $0.group == group }) { SettingRow(def: $0).modifier(RequiresSwitch(key: $0.requires)) }
            }
        }
        if !advanced.isEmpty {
            Section {
                DisclosureGroup("More \(page.title.lowercased()) options", isExpanded: $showAdvanced) {
                    ForEach(advanced) { SettingRow(def: $0) }
                }
            }
        }
    }

    static func groups(_ defs: [SettingDef]) -> [String] {
        var seen: [String] = []
        for d in defs where !seen.contains(d.group) { seen.append(d.group) }
        return seen
    }
}

/// Greys a setting while the switch it depends on is off.
private struct RequiresSwitch: ViewModifier {
    @AppStorage private var on: Bool
    private let active: Bool

    init(key: String?) {
        active = key != nil
        _on = AppStorage(wrappedValue: false, key ?? "pref.unused.requires")
    }

    func body(content: Content) -> some View {
        content.disabled(active && !on)
    }
}

/// One setting. The value is read and written straight to UserDefaults
/// under the setting's key, where the screens that use it read it.
struct SettingRow: View {
    let def: SettingDef
    @State private var showInfo = false
    @State private var pending: Any?
    @State private var tick = 0
    @State private var typing = false
    @State private var typed = ""

    var body: some View {
        // Reading tick redraws the row after a change. The row keeps its
        // identity, so a switch slides and a menu closes as they should
        // instead of the whole row being rebuilt and snapping.
        let _ = tick
        control
            .dsHaptic(.selection, trigger: tick)
            .contextMenu {
                Button("Reset to default", systemImage: "arrow.counterclockwise") {
                    UserDefaults.standard.removeObject(forKey: def.key)
                    withAnimation(.dsSpring) { tick += 1 }
                }
                .disabled(SettingsRegistry.isDefault(def))
            }
            .confirmationDialog(def.title, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                titleVisibility: .visible) {
                Button("Change \(def.title.lowercased())", role: .destructive) {
                    if let v = pending { write(v) }
                    pending = nil
                }
                Button("Keep it as it is", role: .cancel) { pending = nil }
            } message: {
                Text(def.danger?.warning ?? "")
            }
    }

    @ViewBuilder private var control: some View {
        switch def.kind {
        case .toggle:
            Toggle(isOn: Binding(get: { SettingsRegistry.bool(def.key) }, set: { set($0) })) { label }
        case .choice(let options, _):
            Picker(selection: Binding(get: { SettingsRegistry.string(def.key) }, set: { set($0) })) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            } label: { label }
        case .number(let range, let step, let unit, _):
            let value = SettingsRegistry.double(def.key)
            Stepper {
                HStack {
                    label
                    Spacer()
                    // Tap the value to type one: stepping from 250 g to
                    // 3,000 g took 55 taps.
                    Button {
                        typed = Self.editable(value, step: step, unit: unit)
                        typing = true
                    } label: {
                        // In a light field, so it reads as a value you can
                        // tap and type (dim tinted text read as a link).
                        Text(Self.shown(value, step: step, unit: unit))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText(value: value))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Type a value")
                }
            } onIncrement: {
                set(Self.stepped(value, by: 1, step: step, unit: unit, in: range))
            } onDecrement: {
                set(Self.stepped(value, by: -1, step: step, unit: unit, in: range))
            }
            .alert(def.title, isPresented: $typing) {
                TextField("Value", text: $typed)
                    .keyboardType(.decimalPad)
                Button("Set") {
                    if let v = Self.parsed(typed, unit: unit, in: range) { set(v) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("From \(Self.shown(range.lowerBound, step: step, unit: unit)) to \(Self.shown(range.upperBound, step: step, unit: unit)).")
            }
        }
    }

    /// One step up or down. Temperatures are kept in °C in steps of 5; shown
    /// in °F, that jumped 9 °F at a time (482, 491, 500), so in °F a step is
    /// 10 °F, landing on round numbers.
    private static func stepped(_ value: Double, by dir: Double, step: Double, unit: String,
                                in range: ClosedRange<Double>) -> Double {
        if unit == "°C", Prefs.temperatureUnit == .fahrenheit {
            let f = value * 9 / 5 + 32
            let next = ((f / 10).rounded() + dir) * 10
            return min(max((next - 32) * 5 / 9, range.lowerBound), range.upperBound)
        }
        return min(max(value + dir * step, range.lowerBound), range.upperBound)
    }

    /// The value as typed into the field, in the unit shown.
    private static func editable(_ value: Double, step: Double, unit: String) -> String {
        if unit == "°C" { return String(Int(Format.display(Float(value)).rounded())) }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...(step < 1 ? 2 : 0))))
    }

    /// A typed value back in the stored unit, kept within the range.
    private static func parsed(_ text: String, unit: String, in range: ClosedRange<Double>) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").filter { "0123456789.-".contains($0) }
        guard var v = Double(cleaned) else { return nil }
        if unit == "°C", Prefs.temperatureUnit == .fahrenheit { v = (v - 32) * 5 / 9 }
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// "1,000 g", "$20 per kg", "428°F".
    private static func shown(_ value: Double, step: Double, unit: String) -> String {
        if unit == "°C" { return Format.temp(Float(value)) }
        if unit == "× interval" {
            let pct = Int((value * 100).rounded())
            return pct == 100 ? "one full interval" : "\(pct)% of an interval"
        }
        let n = value.formatted(.number.precision(.fractionLength(0...(step < 1 ? 2 : 0))))
        if unit.hasPrefix("$ ") { return "$\(n) \(unit.dropFirst(2))" }
        return "\(n) \(unit)"
    }

    private var label: some View {
        HStack(spacing: 6) {
            Text(def.title)
            Button {
                showInfo = true
            } label: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About \(def.title)")
            .popover(isPresented: $showInfo) {
                Text(def.info)
                    .font(.callout)
                    .padding()
                    .frame(idealWidth: 300)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private func set(_ value: Any) {
        if let danger = def.danger, danger.isRisky(value) {
            pending = value
        } else {
            write(value)
        }
    }

    private func write(_ value: Any) {
        UserDefaults.standard.set(value, forKey: def.key)
        withAnimation(.dsSpring) { tick += 1 }
        AlertCenter.shared.revision += 1
    }
}
