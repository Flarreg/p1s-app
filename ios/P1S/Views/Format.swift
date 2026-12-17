import SwiftUI

enum Format {
    /// A printer temperature (always Celsius) in the unit chosen in Settings.
    static func temp(_ value: Float?) -> String {
        guard let value else { return "–" }
        return "\(Int(display(value).rounded()))°"
    }

    static func tempWithTarget(_ value: Float?, _ target: Float?) -> String {
        guard let target, target > 0 else { return temp(value) }
        return "\(temp(value)) / \(Int(display(target).rounded()))°"
    }

    /// Celsius → the chosen unit, as a number (for rolling digits).
    static func display(_ celsius: Float) -> Float {
        Prefs.temperatureUnit == .fahrenheit ? celsius * 9 / 5 + 32 : celsius
    }

    /// "°C" or "°F", for labels next to a setpoint.
    static var unitSymbol: String { Prefs.temperatureUnit == .fahrenheit ? "°F" : "°C" }

    static func duration(minutes: UInt32?) -> String {
        guard let minutes else { return "–" }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func finishTime(minutes: UInt32?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let date = Date().addingTimeInterval(TimeInterval(minutes) * 60)
        let sameDay = Calendar.current.isDateInToday(date)
        return sameDay
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    static func percent(_ value: UInt8?) -> String {
        guard let value else { return "–" }
        return "\(value)%"
    }

    static func speed(_ speed: PrintSpeed) -> String {
        switch speed {
        case .silent: "Silent"
        case .standard: "Standard"
        case .sport: "Sport"
        case .ludicrous: "Ludicrous"
        }
    }

    static func connection(_ state: ConnectionState) -> String {
        switch state {
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .reconnecting(_, let attempt): attempt > 1 ? "Reconnecting (try \(attempt))…" : "Reconnecting…"
        case .wrongAccessCode: "Wrong access code"
        case .certificateChanged: "Printer identity changed"
        case .closed: "Not connected"
        }
    }
}

extension Color {
    /// `RRGGBB` hex from the printer or slicer.
    init?(hex: String?) {
        guard let hex, hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self.init(
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255
        )
    }
}

extension JobState {
    var tint: Color {
        switch self {
        case .printing, .preparing: .accentColor
        case .paused: .orange
        case .failed: .red
        case .finished: .green
        case .idle, .unknown: .secondary
        }
    }

    /// The backdrop colour for this state: `nil` (the accent colour) when idle.
    var activeTint: Color? {
        switch self {
        case .idle, .unknown: nil
        default: tint
        }
    }
}

/// A glass card used across the app.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    var tint: Color?
    var content: Content
    @AppStorage(PrefKey.density) private var density = Density.comfortable

    init(title: String? = nil, systemImage: String? = nil, tint: Color? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: density == .compact ? 10 : 14) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .labelStyle(.titleAndIcon)
            }
            content
        }
        .padding(density.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(in: DS.card, tint: tint.map { $0.opacity(0.25) })
        .scrollReveal()
    }
}

/// A coloured dot for a filament.
struct FilamentSwatch: View {
    var hex: String?
    var size: CGFloat = 22

    var body: some View {
        Circle()
            .fill(Color(hex: hex) ?? Color.gray.opacity(0.25))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
            .frame(width: size, height: size)
    }
}
