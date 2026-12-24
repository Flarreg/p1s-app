import SwiftUI

enum Format {
    /// A whole number for display. `Int(x)` traps on NaN, infinity or a
    /// value past Int's range, and a printer report or a damaged file can
    /// carry any of them; this gives 0 or the nearest end instead.
    static func whole(_ x: Double) -> Int {
        guard x.isFinite else { return 0 }
        let r = x.rounded()
        if r >= Double(Int.max) { return Int.max }
        if r <= Double(Int.min) { return Int.min }
        return Int(r)
    }

    static func whole(_ x: Float) -> Int { whole(Double(x)) }

    /// Seconds as whole minutes for `duration(minutes:)`: never negative.
    static func minutes(seconds: Double) -> UInt32 {
        UInt32(clamping: max(0, whole(seconds / 60)))
    }
    /// A printer temperature (always Celsius) in the unit chosen in Settings.
    /// The AMS humidity level in words. The AMS counts 1 as the wettest
    /// and 5 as the driest, which reads backwards as a bare number, so
    /// only the word is shown.
    static func humidity(_ level: UInt8) -> String {
        let word: String
        switch level {
        case ...1: word = "Wet"
        case 2: word = "Damp"
        case 3: word = "Fair"
        default: word = "Dry"
        }
        return word
    }

    /// The printer's "-48dBm" as "Strong · −48 dBm".
    static func wifi(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.replacingOccurrences(of: "dBm", with: "").trimmingCharacters(in: .whitespaces)
        guard let dbm = Int(digits) else { return raw }
        let word = dbm >= -55 ? "Strong" : dbm >= -70 ? "Good" : dbm >= -80 ? "Weak" : "Very weak"
        return "\(word) · \(dbm < 0 ? "−" : "")\(abs(dbm)) dBm"
    }

    static func temp(_ value: Float?) -> String {
        guard let value else { return "–" }
        return "\(whole(display(value)))\(unitSymbol)"
    }

    static func tempWithTarget(_ value: Float?, _ target: Float?) -> String {
        guard let target, target > 0 else { return temp(value) }
        return "\(temp(value)) / \(whole(display(target)))\(unitSymbol)"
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

    /// The printer's file listing gives "Dec 14 10:02" (24-hour, this year)
    /// or "Dec 14 2025" (older). Show it in the iPad's own date and time style.
    static func listingDate(_ raw: String) -> String {
        if let cached = listingCache[raw] { return cached }
        var out = raw
        if let d = listingDateValue(raw) {
            out = raw.split(separator: " ").last?.contains(":") == true
                ? d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
                : d.formatted(date: .abbreviated, time: .omitted)
        }
        listingCache[raw] = out
        return out
    }

    private static let listingTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm yyyy"
        return f
    }()
    private static let listingYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d yyyy"
        return f
    }()

    /// The listing's date as a date, for sorting; nil if it can't be read.
    static func listingDateValue(_ raw: String) -> Date? {
        let parts = raw.split(separator: " ").map(String.init)
        guard parts.count == 3 else { return nil }
        // Two formatters made once: a list of timelapses read each date
        // through here, and making a DateFormatter is slow.
        if parts[2].contains(":") {
            let f = listingTimeFormatter
            let year = Calendar.current.component(.year, from: Date())
            guard var d = f.date(from: "\(raw) \(year)") else { return nil }
            // A listing from late December read in January is last year's.
            if d > Date().addingTimeInterval(86_400) {
                d = Calendar.current.date(byAdding: .year, value: -1, to: d) ?? d
            }
            return d
        }
        return listingYearFormatter.date(from: raw)
    }
    nonisolated(unsafe) private static var listingCache: [String: String] = [:]

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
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
        // RRGGBB, or RRGGBBAA with or without a leading #: the colour part.
        guard let raw = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) else { return nil }
        let digits = raw.prefix(6)
        guard digits.count == 6, raw.count == 6 || raw.count == 8, let v = UInt32(digits, radix: 16) else { return nil }
        self.init(
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255
        )
    }
}

extension Color {
    /// `RRGGBB` hex for the printer, from the colour in sRGB.
    var hexRGB: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

extension JobState {
    var tint: Color {
        switch self {
        case .printing, .preparing: Color.appAccent
        case .paused: .statusOrange
        case .failed: .statusRed
        case .finished: .statusGreen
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

/// A coloured dot for a filament.
struct FilamentSwatch: View {
    var hex: String?
    var size: CGFloat = 22

    /// Strong enough in dark mode that a black spool's dot stays visible,
    /// and in light mode that a white one does (3.4:1 on white).
    private static let ring = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.5) : UIColor(white: 0, alpha: 0.45)
    })

    var body: some View {
        Circle()
            .fill(Color(hex: hex) ?? Color.gray.opacity(0.25))
            .overlay(Circle().strokeBorder(Self.ring, lineWidth: 1))
            .frame(width: size, height: size)
    }
}
