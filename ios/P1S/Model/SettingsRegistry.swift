import Foundation

/// Settings described once: label, one-line explanation, where it lives,
/// its kind and default, and whether a value is risky. The settings pages
/// draw rows from these, search finds them, and "Reset" knows the default.
///
/// Only settings the app actually reads are listed here; each one says in
/// `usedBy` what it changes, so nothing is decoration.
struct SettingDef: Identifiable {
    enum Kind {
        case toggle(Bool)
        case choice([(value: String, title: String)], String)
        case number(ClosedRange<Double>, step: Double, unit: String, Double)
    }

    let key: String
    let title: String
    /// One line on what it does, shown in its info popover and searched.
    let info: String
    let page: SettingsPage
    /// A heading inside the page.
    let group: String
    let kind: Kind
    /// Shown under the page's Advanced disclosure.
    var advanced = false
    /// When set, picking a value it returns true for asks first, with this
    /// warning.
    var danger: (warning: String, isRisky: (Any) -> Bool)?
    /// Words that should find it besides its title and explanation.
    var keywords: [String] = []
    /// The key of a switch (off by default) that this setting only matters
    /// with; the row is greyed while that switch is off.
    var requires: String?

    var id: String { key }
}

enum SettingKey {
    // Controls
    static let jogStep = "pref.controls.jogStep"
    static let jogSpeedXY = "pref.controls.jogSpeedXY"
    static let jogSpeedZ = "pref.controls.jogSpeedZ"
    static let holdToRepeat = "pref.controls.holdToRepeat"
    static let repeatInterval = "pref.controls.repeatInterval"
    static let keyboardJog = "pref.controls.keyboardJog"
    static let confirmHome = "pref.controls.confirmHome"
    static let nozzleWarnAbove = "pref.controls.nozzleWarnAbove"
    static let bedWarnAbove = "pref.controls.bedWarnAbove"
    static let extrudeLength = "pref.controls.extrudeLength"
    static let gcodeConsole = "pref.controls.gcodeConsole"
    // Safety
    static let confirmDeleteFiles = "pref.safety.confirmDeleteFiles"
    static let confirmClearHistory = "pref.safety.confirmClearHistory"
    static let confirmStop = "pref.safety.confirmStop"
    // Library
    static let tileSize = "pref.library.tileSize"
    static let showFileType = "pref.library.showFileType"
    static let showPrintCount = "pref.library.showPrintCount"
    static let favoritesFirst = "pref.library.favoritesFirst"
    // CAD
    static let cadShowHistory = "pref.cad.showHistory"
    static let cadAutoDimensions = "pref.cad.autoDimensions"
    static let cadEdgeWidth = "pref.cad.edgeWidth"
    static let cadSketchWidth = "pref.cad.sketchWidth"
    // Search
    static let typoTolerance = "pref.search.typos"
    // Playground
    static let traceLift = "pref.playground.traceLift"
    static let traceSpeed = "pref.playground.traceSpeed"
    static let musicMaxMinutes = "pref.playground.musicMaxMinutes"
    // Appearance
    static let textSize = "pref.look.textSize"
    static let fontStyle = "pref.look.fontStyle"
    static let trueBlack = "pref.look.trueBlack"
    static let tintStrength = "pref.look.tintStrength"
    static let sidebarBadges = "pref.look.sidebarBadges"
    static let alertColors = "pref.look.alertColors"
    static let viewerBackground = "pref.look.viewerBackground"
    static let viewerGrid = "pref.look.viewerGrid"
    static let modelColor = "pref.look.modelColor"
    static let cadEdgeColor = "pref.look.cadEdgeColor"
    static let cadSelectionColor = "pref.look.cadSelectionColor"
    static let cadSketchColor = "pref.look.cadSketchColor"
    // Filament and cost
    static let spoolTracking = "pref.filament.spoolTracking"
    static let spoolRollGrams = "pref.filament.rollGrams"
    static let spoolLowGrams = "pref.filament.lowGrams"
    static let costShow = "pref.filament.costShow"
    static let costPerKg = "pref.filament.costPerKg"
    static let powerWatts = "pref.filament.powerWatts"
    static let powerPrice = "pref.filament.powerPrice"
    static let purgeEnabled = "pref.filament.purge"
    static let purgeLean = "pref.filament.purgeLean"
    static let purgeIntoInfill = "pref.filament.purgeInfill"
    static let purgeIntoSupport = "pref.filament.purgeSupport"
}

enum SettingsRegistry {
    static let all: [SettingDef] = controls + safety + library + cad + general + playground + filament + appearance

    /// Looked up by key on every read, many times a frame on busy screens,
    /// so it's a dictionary rather than a search through the list.
    private static let byKey: [String: SettingDef] = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    static func def(_ key: String) -> SettingDef? { byKey[key] }

    static func on(_ page: SettingsPage) -> [SettingDef] { all.filter { $0.page == page } }

    // MARK: Reading values

    static func bool(_ key: String) -> Bool {
        let d = UserDefaults.standard
        if d.object(forKey: key) != nil { return d.bool(forKey: key) }
        if case .toggle(let v)? = def(key)?.kind { return v }
        return false
    }

    static func double(_ key: String) -> Double {
        let d = UserDefaults.standard
        guard case .number(let range, _, _, let v)? = def(key)?.kind else { return d.double(forKey: key) }
        guard d.object(forKey: key) != nil else { return v }
        let stored = d.double(forKey: key)
        return stored.isFinite ? min(max(stored, range.lowerBound), range.upperBound) : v
    }

    static func string(_ key: String) -> String {
        let d = UserDefaults.standard
        guard case .choice(let options, let v)? = def(key)?.kind else { return d.string(forKey: key) ?? "" }
        let stored = d.string(forKey: key) ?? v
        return options.contains { $0.value == stored } ? stored : v
    }

    static func isDefault(_ def: SettingDef) -> Bool {
        UserDefaults.standard.object(forKey: def.key) == nil
    }

    static func reset(_ defs: [SettingDef]) {
        for d in defs { UserDefaults.standard.removeObject(forKey: d.key) }
    }

    // MARK: Definitions

    static let controls: [SettingDef] = [
        SettingDef(key: SettingKey.jogStep, title: "Starting step", info: "How far one tap on the jog pad moves, when Controls opens.",
                   page: .controls, group: "Jog pad",
                   kind: .choice([("0.1", "0.1 mm"), ("1", "1 mm"), ("10", "10 mm"), ("50", "50 mm")], "10"),
                   keywords: ["move", "distance", "nozzle", "toolhead"]),
        SettingDef(key: SettingKey.jogSpeedXY, title: "Toolhead speed", info: "How fast X and Y moves go.",
                   page: .controls, group: "Jog pad", kind: .number(5...200, step: 5, unit: "mm/s", 50),
                   keywords: ["feed", "move"]),
        SettingDef(key: SettingKey.jogSpeedZ, title: "Bed speed", info: "How fast the bed moves up and down. Slow is kinder to the lead screws.",
                   page: .controls, group: "Jog pad", kind: .number(1...15, step: 1, unit: "mm/s", 10),
                   keywords: ["z", "feed"]),
        SettingDef(key: SettingKey.holdToRepeat, title: "Hold to keep moving", info: "Holding a jog button repeats the move until you let go.",
                   page: .controls, group: "Jog pad", kind: .toggle(true)),
        SettingDef(key: SettingKey.repeatInterval, title: "Repeat every", info: "Time between repeated moves while you hold a jog button.",
                   page: .controls, group: "Jog pad", kind: .number(150...800, step: 50, unit: "ms", 300), advanced: true),
        SettingDef(key: SettingKey.keyboardJog, title: "Arrow keys move the toolhead", info: "With a keyboard, the arrows jog X and Y and Page Up and Page Down jog Z on the remote control.",
                   page: .controls, group: "Jog pad", kind: .toggle(true), keywords: ["keyboard", "shortcut"]),
        SettingDef(key: SettingKey.confirmHome, title: "Ask before homing", info: "Homing moves every axis to its end. Turn this on if the bed often has things on it.",
                   page: .controls, group: "Motion", kind: .toggle(false)),
        SettingDef(key: SettingKey.nozzleWarnAbove, title: "Warn above nozzle", info: "Setting the nozzle hotter than this asks first. Only hardened nozzles and engineering filaments need it this hot.",
                   page: .controls, group: "Heaters", kind: .number(200...300, step: 5, unit: "°C", 270),
                   keywords: ["temperature", "hotend", "hot"]),
        SettingDef(key: SettingKey.bedWarnAbove, title: "Warn above bed", info: "Setting the bed hotter than this asks first.",
                   page: .controls, group: "Heaters", kind: .number(60...100, step: 5, unit: "°C", 90),
                   keywords: ["temperature", "plate"]),
        SettingDef(key: SettingKey.extrudeLength, title: "Extrude length", info: "How much filament one press of Feed or Retract moves.",
                   page: .controls, group: "Extruder", kind: .number(1...50, step: 1, unit: "mm", 10),
                   keywords: ["filament", "feed", "retract"]),
        SettingDef(key: SettingKey.gcodeConsole, title: "G-code console", info: "Type raw G-code for the printer. It runs exactly what you type, with no checks.",
                   page: .controls, group: "Advanced", kind: .toggle(true), advanced: true,
                   keywords: ["gcode", "terminal", "command", "raw"]),
    ]

    static let safety: [SettingDef] = [
        SettingDef(key: PrefKey.alertMinorHours, title: "Show maintenance this early", info: "How many print hours before it's due a maintenance job starts to show on the Device badge.",
                   page: .safety, group: "Maintenance alerts", kind: .number(0...200, step: 5, unit: "h", 20),
                   keywords: ["reminder", "due", "upkeep"]),
        SettingDef(key: PrefKey.alertCriticalShare, title: "Hold printing when a job is overdue by", info: "Once a job is overdue by this much of its interval, printing needs three confirmations, the last with “print anyway” typed.",
                   page: .safety, group: "Maintenance alerts", kind: .number(0.25...3, step: 0.25, unit: "× interval", 1),
                   keywords: ["critical", "block"]),
        SettingDef(key: PrefKey.alertCriticalGate, title: "Hold printing for critical problems", info: "Critical problems need three confirmations before a print, the last with “print anyway” typed. Off, they ask once like serious ones.",
                   page: .safety, group: "Before printing", kind: .toggle(true),
                   danger: ("With this off, a problem that could damage the printer only asks once before printing. You can turn it back on any time.", { ($0 as? Bool) == false }),
                   keywords: ["critical", "gate", "warning", "block"]),
        SettingDef(key: SettingKey.confirmStop, title: "Ask before stopping a print", info: "Stopping can't be undone; the print can't continue from where it stopped.",
                   page: .safety, group: "Before printing", kind: .toggle(true),
                   danger: ("One tap on Stop will end the print straight away, with no way back.", { ($0 as? Bool) == false }),
                   keywords: ["cancel", "abort"]),
        SettingDef(key: SettingKey.confirmDeleteFiles, title: "Ask before deleting SD card files", info: "Files deleted from the printer's card are gone for good.",
                   page: .safety, group: "Deleting", kind: .toggle(true),
                   danger: ("Files on the printer's card will be deleted at once, with no undo.", { ($0 as? Bool) == false })),
        SettingDef(key: SettingKey.confirmClearHistory, title: "Ask before clearing history", info: "Clearing print history can't be undone.",
                   page: .safety, group: "Deleting", kind: .toggle(true),
                   danger: ("History will be cleared at once, with no undo.", { ($0 as? Bool) == false })),
    ]

    static let library: [SettingDef] = [
        SettingDef(key: SettingKey.tileSize, title: "Tile size", info: "How big the model tiles are.",
                   page: .library, group: "Layout",
                   kind: .choice([("small", "Small"), ("medium", "Medium"), ("large", "Large")], "medium"),
                   keywords: ["grid", "thumbnail"]),
        SettingDef(key: SettingKey.showFileType, title: "Show file type", info: "A small 3MF or STL label on each tile, shown once the library has more than one kind of file.",
                   page: .library, group: "Layout", kind: .toggle(true)),
        SettingDef(key: SettingKey.showPrintCount, title: "Show times printed", info: "How often you've printed each model, under its name.",
                   page: .library, group: "Layout", kind: .toggle(true)),
        SettingDef(key: SettingKey.favoritesFirst, title: "Favorites first", info: "Favorite models come before the rest, whatever the sort.",
                   page: .library, group: "Order", kind: .toggle(false), keywords: ["favorites", "star"]),
    ]

    static let cad: [SettingDef] = [
        SettingDef(key: SettingKey.cadShowHistory, title: "Show the feature history", info: "The list of features down the left of the CAD workspace.",
                   page: .cad, group: "Workspace", kind: .toggle(true), keywords: ["tree", "browser", "timeline"]),
        SettingDef(key: SettingKey.cadAutoDimensions, title: "Size new shapes", info: "New rectangles get a width and height, and circles a diameter, ready to type over.",
                   page: .cad, group: "Sketch", kind: .toggle(true), keywords: ["dimension", "constraint", "auto"]),
        SettingDef(key: SettingKey.cadEdgeWidth, title: "Edge width", info: "How thick model edges are drawn.",
                   page: .cad, group: "Display", kind: .number(0.5...4, step: 0.5, unit: "pt", 1.5), advanced: true,
                   keywords: ["line", "outline"]),
        SettingDef(key: SettingKey.cadSketchWidth, title: "Sketch line width", info: "How thick sketch lines are drawn in 3D.",
                   page: .cad, group: "Display", kind: .number(1...5, step: 0.5, unit: "pt", 2.5), advanced: true),
    ]

    static let general: [SettingDef] = [
        SettingDef(key: SettingKey.typoTolerance, title: "Allow typos in search", info: "Searches find close spellings, so \u{201C}nozle\u{201D} finds Nozzle.",
                   page: .performance, group: "Search", kind: .toggle(true), keywords: ["spelling", "fuzzy"]),
    ]

    static let playground: [SettingDef] = [
        SettingDef(key: SettingKey.traceLift, title: "Lower the bed first by", info: "How far the bed drops before tracing an outline or a drawing, so the nozzle clears the plate.",
                   page: .controls, group: "Playground", kind: .number(2...20, step: 1, unit: "mm", 5), advanced: true,
                   keywords: ["trace", "draw", "outline", "footprint"]),
        SettingDef(key: SettingKey.traceSpeed, title: "Tracing speed", info: "How fast the toolhead traces outlines and drawings.",
                   page: .controls, group: "Playground", kind: .number(10...150, step: 10, unit: "mm/s", 50), advanced: true),
        SettingDef(key: SettingKey.musicMaxMinutes, title: "Longest tune", info: "Music on the motors stops after this long.",
                   page: .controls, group: "Playground", kind: .number(1...10, step: 1, unit: "min", 3), advanced: true,
                   keywords: ["music", "song", "midi"]),
    ]

    static let filament: [SettingDef] = [
        SettingDef(key: SettingKey.spoolTracking, title: "Count what's left on each roll",
                   info: "Takes each print's filament off the roll it used. Only prints started from this app are counted.",
                   page: .filament, group: "Rolls", kind: .toggle(true),
                   keywords: ["spool", "roll", "grams", "remaining", "left", "tracker"]),
        SettingDef(key: SettingKey.spoolRollGrams, title: "New roll weight",
                   info: "Filament on a new roll, not counting the spool itself. Most rolls are 1 kg.",
                   page: .filament, group: "Rolls", kind: .number(250...3000, step: 50, unit: "g", 1000),
                   keywords: ["spool", "kg"]),
        SettingDef(key: SettingKey.spoolLowGrams, title: "Running low at",
                   info: "A roll with less than this left gets a badge. Under 20 g it also asks before printing.",
                   page: .filament, group: "Rolls", kind: .number(20...500, step: 10, unit: "g", 100),
                   keywords: ["spool", "low", "alert", "warning", "empty"]),
        SettingDef(key: SettingKey.costShow, title: "Show print cost",
                   info: "Shows what a print costs on the print screen, from the prices below.",
                   page: .filament, group: "Cost", kind: .toggle(true),
                   keywords: ["price", "money", "expense"]),
        SettingDef(key: SettingKey.costPerKg, title: "Filament price",
                   info: "What a 1 kg roll costs you, in your own currency.",
                   page: .filament, group: "Cost", kind: .number(0...200, step: 1, unit: "$ per kg", 20),
                   keywords: ["price", "money", "spool", "roll"]),
        SettingDef(key: SettingKey.powerPrice, title: "Electricity price",
                   info: "What a kilowatt hour costs you. Leave it at 0 to price filament only.",
                   page: .filament, group: "Cost", kind: .number(0...1, step: 0.01, unit: "per kWh", 0), advanced: true,
                   keywords: ["power", "energy", "kwh", "bill"]),
        SettingDef(key: SettingKey.powerWatts, title: "Printer power draw",
                   info: "Average power while printing. A P1S uses roughly 100 to 150 W printing PLA, more with a hot bed.",
                   page: .filament, group: "Cost", kind: .number(30...1000, step: 10, unit: "W", 120), advanced: true,
                   keywords: ["power", "watts", "energy"]),
        SettingDef(key: SettingKey.purgeEnabled, title: "Plan purges by color",
                   info: "Purges less between similar colors and more from dark to light, on multicolor prints your PC slices.",
                   page: .filament, group: "Filament saving", kind: .toggle(false),
                   keywords: ["purge", "flush", "waste", "poop", "multicolor", "multicolor", "ams", "prime"]),
        SettingDef(key: SettingKey.purgeLean, title: "How much to cut",
                   info: "Lean saves the most filament, but a tint of the last color can show at each change.",
                   page: .filament, group: "Filament saving",
                   kind: .choice([("0.2", "Cautious"), ("0.5", "Balanced"), ("0.8", "Lean")], "0.5"),
                   keywords: ["purge", "flush", "aggressive"], requires: SettingKey.purgeEnabled),
        SettingDef(key: SettingKey.purgeIntoInfill, title: "Purge into infill",
                   info: "Uses some purge filament as infill, where nobody sees the mixed color, instead of wasting it.",
                   page: .filament, group: "Filament saving", kind: .toggle(true),
                   keywords: ["purge", "flush", "infill"]),
        SettingDef(key: SettingKey.purgeIntoSupport, title: "Purge into supports",
                   info: "Same for supports. They come out in mixed colors, which is fine since they're removed.",
                   page: .filament, group: "Filament saving", kind: .toggle(false), advanced: true,
                   keywords: ["purge", "flush", "support"]),
    ]

    static let appearance: [SettingDef] = [
        SettingDef(key: SettingKey.textSize, title: "Text size",
                   info: "Makes all text in the app smaller or bigger. Automatic follows iPadOS Settings.",
                   page: .appearance, group: "Text",
                   kind: .choice([("system", "Automatic"), ("small", "Smaller"), ("large", "Larger"), ("xlarge", "Largest")], "system"),
                   keywords: ["font", "size", "big", "small", "zoom", "readable"]),
        SettingDef(key: SettingKey.fontStyle, title: "Font",
                   info: "Rounded softens the letters and numbers. Standard is the plain system font.",
                   page: .appearance, group: "Text",
                   kind: .choice([("default", "Standard"), ("rounded", "Rounded")], "default"),
                   keywords: ["typeface", "rounded", "numbers"]),
        SettingDef(key: SettingKey.trueBlack, title: "Pure black in dark mode",
                   info: "Uses black behind everything in dark mode, instead of dark gray.",
                   page: .appearance, group: "Color", kind: .toggle(false),
                   keywords: ["oled", "black", "dark", "amoled"]),
        SettingDef(key: SettingKey.alertColors, title: "Alert colors",
                   info: "Color-blind friendly swaps yellow, orange and red for blue, orange and purple on alert badges.",
                   page: .appearance, group: "Color",
                   kind: .choice([("standard", "Standard"), ("safe", "Color-blind friendly")], "standard"),
                   keywords: ["color blind", "colorblind", "accessibility", "badge", "red", "green"]),
        SettingDef(key: SettingKey.tintStrength, title: "Background tint strength",
                   info: "How strong the color wash is when Background is set to Tinted.",
                   page: .appearance, group: "Color", kind: .number(0.25...2, step: 0.25, unit: "×", 1), advanced: true,
                   keywords: ["tint", "wash", "background"]),
        SettingDef(key: SettingKey.sidebarBadges, title: "Badges in the sidebar",
                   info: "Shows print progress, queue counts and the alert badge next to sidebar items.",
                   page: .appearance, group: "Sidebar", kind: .toggle(true),
                   keywords: ["badge", "count", "progress", "sidebar"]),
        SettingDef(key: SettingKey.viewerBackground, title: "3D view background",
                   info: "Behind models in the Library, Explore and Print previews. Takes effect next time a 3D view opens.",
                   page: .appearance, group: "3D views",
                   kind: .choice([("clear", "Match the app"), ("dark", "Dark"), ("light", "Light")], "clear"),
                   keywords: ["viewer", "preview", "model", "background", "scene"]),
        SettingDef(key: SettingKey.viewerGrid, title: "Grid on the plate",
                   info: "Lines every 32 mm on the build plate, to judge size.",
                   page: .appearance, group: "3D views", kind: .toggle(true),
                   keywords: ["grid", "plate", "lines", "bed"]),
        SettingDef(key: SettingKey.modelColor, title: "Model color",
                   info: "Filament uses the color the file asks for. Gray shows shape best.",
                   page: .appearance, group: "3D views",
                   kind: .choice([("filament", "Filament color"), ("grey", "Gray"), ("accent", "Accent color")], "filament"),
                   keywords: ["model", "color", "color", "preview"]),
        SettingDef(key: SettingKey.cadEdgeColor, title: "Edges",
                   info: "The outline drawn along a body's edges in CAD.",
                   page: .appearance, group: "CAD",
                   kind: .choice([("dark", "Dark"), ("light", "Light"), ("accent", "Accent color")], "dark"),
                   keywords: ["cad", "edge", "outline", "lines"]),
        SettingDef(key: SettingKey.cadSelectionColor, title: "Selection",
                   info: "The color of picked faces, edges and points in CAD.",
                   page: .appearance, group: "CAD",
                   kind: .choice([("orange", "Orange"), ("accent", "Accent color"), ("green", "Green"), ("pink", "Pink")], "orange"),
                   keywords: ["cad", "select", "highlight", "pick"]),
        SettingDef(key: SettingKey.cadSketchColor, title: "Sketch lines",
                   info: "The color of sketches and their dimensions in CAD.",
                   page: .appearance, group: "CAD",
                   kind: .choice([("blue", "Blue"), ("accent", "Accent color"), ("purple", "Purple"), ("teal", "Teal")], "blue"),
                   keywords: ["cad", "sketch", "lines", "drawing"]),
    ]
}
