package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Settings described once, as on the iPad (SettingsRegistry.swift): label,
 * one-line explanation, page, group, kind and default, and a warning when a
 * value is risky. Settings pages draw rows from these, search finds them, and
 * Reset knows the default. Keys match the iPad's.
 */
enum class Page(val title: String) {
    CONTROLS("Controls"), SAFETY("Warnings and safety"), LIBRARY("Library"), CAD("CAD"),
    PERFORMANCE("Performance"), FILAMENT("Filament and cost"), APPEARANCE("Appearance"),
}

sealed class Kind {
    data class Toggle(val default: Boolean) : Kind()
    data class Choice(val options: List<Pair<String, String>>, val default: String) : Kind()
    data class Number(val min: Double, val max: Double, val step: Double, val unit: String, val default: Double) : Kind()
}

data class SettingDef(
    val key: String,
    val title: String,
    val info: String,
    val page: Page,
    val group: String,
    val kind: Kind,
    val advanced: Boolean = false,
    /** Turning this switch off asks first, with this warning. */
    val danger: String? = null,
    val keywords: List<String> = emptyList(),
    /** A switch this one only matters with; greyed while that is off. */
    val requires: String? = null,
)

object SettingKey {
    const val jogStep = "pref.controls.jogStep"
    const val jogSpeedXY = "pref.controls.jogSpeedXY"
    const val jogSpeedZ = "pref.controls.jogSpeedZ"
    const val holdToRepeat = "pref.controls.holdToRepeat"
    const val repeatInterval = "pref.controls.repeatInterval"
    const val keyboardJog = "pref.controls.keyboardJog"
    const val confirmHome = "pref.controls.confirmHome"
    const val nozzleWarnAbove = "pref.controls.nozzleWarnAbove"
    const val bedWarnAbove = "pref.controls.bedWarnAbove"
    const val extrudeLength = "pref.controls.extrudeLength"
    const val gcodeConsole = "pref.controls.gcodeConsole"
    const val alertMinorHours = "pref.alerts.minorHours"
    const val alertCriticalShare = "pref.alerts.criticalShare"
    const val alertCriticalGate = "pref.alerts.criticalGate"
    const val confirmDeleteFiles = "pref.safety.confirmDeleteFiles"
    const val confirmClearHistory = "pref.safety.confirmClearHistory"
    const val confirmStop = "pref.safety.confirmStop"
    const val tileSize = "pref.library.tileSize"
    const val showFileType = "pref.library.showFileType"
    const val showPrintCount = "pref.library.showPrintCount"
    const val favoritesFirst = "pref.library.favoritesFirst"
    const val cadShowHistory = "pref.cad.showHistory"
    const val cadAutoDimensions = "pref.cad.autoDimensions"
    const val cadEdgeWidth = "pref.cad.edgeWidth"
    const val cadSketchWidth = "pref.cad.sketchWidth"
    const val typoTolerance = "pref.search.typos"
    const val traceLift = "pref.playground.traceLift"
    const val traceSpeed = "pref.playground.traceSpeed"
    const val musicMaxMinutes = "pref.playground.musicMaxMinutes"
    const val textSize = "pref.look.textSize"
    const val fontStyle = "pref.look.fontStyle"
    const val trueBlack = "pref.look.trueBlack"
    const val tintStrength = "pref.look.tintStrength"
    const val sidebarBadges = "pref.look.sidebarBadges"
    const val alertColors = "pref.look.alertColors"
    const val viewerBackground = "pref.look.viewerBackground"
    const val viewerGrid = "pref.look.viewerGrid"
    const val modelColor = "pref.look.modelColor"
    const val cadEdgeColor = "pref.look.cadEdgeColor"
    const val cadSelectionColor = "pref.look.cadSelectionColor"
    const val cadSketchColor = "pref.look.cadSketchColor"
    const val spoolTracking = "pref.filament.spoolTracking"
    const val spoolRollGrams = "pref.filament.rollGrams"
    const val spoolLowGrams = "pref.filament.lowGrams"
    const val costShow = "pref.filament.costShow"
    const val costPerKg = "pref.filament.costPerKg"
    const val powerWatts = "pref.filament.powerWatts"
    const val powerPrice = "pref.filament.powerPrice"
    const val purgeEnabled = "pref.filament.purge"
    const val purgeLean = "pref.filament.purgeLean"
    const val purgeIntoInfill = "pref.filament.purgeInfill"
    const val purgeIntoSupport = "pref.filament.purgeSupport"
}

/** Reads and writes the registry's values. [version] changes on every write, so screens redraw. */
class Settings(context: Context) {
    private val p = context.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val _version = MutableStateFlow(0)
    val version: StateFlow<Int> = _version
    private val boolFlows = mutableMapOf<String, MutableStateFlow<Boolean>>()

    /** A switch's value that screens can follow. */
    fun boolFlow(key: String): StateFlow<Boolean> = boolFlows.getOrPut(key) { MutableStateFlow(bool(key)) }

    private fun changed() {
        _version.value++
        boolFlows.forEach { (k, f) -> f.value = bool(k) }
    }

    fun bool(key: String): Boolean {
        if (p.contains(key)) return p.getBoolean(key, false)
        return (def(key)?.kind as? Kind.Toggle)?.default ?: false
    }

    /** A switch that isn't in the registry, with its own default. */
    fun boolOr(key: String, default: Boolean) = if (p.contains(key)) p.getBoolean(key, default) else default
    fun has(key: String) = p.contains(key)
    fun remove(keys: List<String>) { val e = p.edit(); keys.forEach { e.remove(it) }; e.apply(); changed() }

    fun double(key: String): Double {
        val k = def(key)?.kind as? Kind.Number ?: return p.getFloat(key, 0f).toDouble()
        if (!p.contains(key)) return k.default
        val v = p.getFloat(key, k.default.toFloat()).toDouble()
        return if (v.isFinite()) v.coerceIn(k.min, k.max) else k.default
    }

    fun string(key: String): String {
        val k = def(key)?.kind as? Kind.Choice ?: return p.getString(key, "") ?: ""
        val v = p.getString(key, k.default) ?: k.default
        return if (k.options.any { it.first == v }) v else k.default
    }

    fun set(key: String, value: Boolean) { p.edit().putBoolean(key, value).apply(); changed() }
    fun set(key: String, value: Double) { p.edit().putFloat(key, value.toFloat()).apply(); changed() }
    fun set(key: String, value: String) { p.edit().putString(key, value).apply(); changed() }

    fun isDefault(d: SettingDef) = !p.contains(d.key)
    fun reset(defs: List<SettingDef>) {
        val e = p.edit(); defs.forEach { e.remove(it.key) }; e.apply(); changed()
    }

    companion object {
        fun def(key: String): SettingDef? = byKey[key]
        fun on(page: Page): List<SettingDef> = all.filter { it.page == page }
        private val byKey by lazy { all.associateBy { it.key } }

        val all: List<SettingDef> = listOf(
        SettingDef(
            "pref.controls.jogStep",
            "Starting step",
            "How far one tap on the jog pad moves, when Controls opens.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Choice(listOf("0.1" to "0.1 mm", "1" to "1 mm", "10" to "10 mm", "50" to "50 mm"), "10"),
            keywords = listOf("move", "distance", "nozzle", "toolhead")
        ),
        SettingDef(
            "pref.controls.jogSpeedXY",
            "Toolhead speed",
            "How fast X and Y moves go.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Number(5.0, 200.0, 5.0, "mm/s", 50.0),
            keywords = listOf("feed", "move")
        ),
        SettingDef(
            "pref.controls.jogSpeedZ",
            "Bed speed",
            "How fast the bed moves up and down. Slow is kinder to the lead screws.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Number(1.0, 15.0, 1.0, "mm/s", 10.0),
            keywords = listOf("z", "feed")
        ),
        SettingDef(
            "pref.controls.holdToRepeat",
            "Hold to keep moving",
            "Holding a jog button repeats the move until you let go.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Toggle(true)
        ),
        SettingDef(
            "pref.controls.repeatInterval",
            "Repeat every",
            "Time between repeated moves while you hold a jog button.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Number(150.0, 800.0, 50.0, "ms", 300.0),
            advanced = true
        ),
        SettingDef(
            "pref.controls.keyboardJog",
            "Arrow keys move the toolhead",
            "With a keyboard, the arrows jog X and Y and Page Up and Page Down jog Z on the jog pad.",
            Page.CONTROLS,
            "Jog pad",
            Kind.Toggle(true),
            keywords = listOf("keyboard", "shortcut")
        ),
        SettingDef(
            "pref.controls.confirmHome",
            "Ask before homing",
            "Homing moves every axis to its end. Turn this on if the bed often has things on it.",
            Page.CONTROLS,
            "Motion",
            Kind.Toggle(false)
        ),
        SettingDef(
            "pref.controls.nozzleWarnAbove",
            "Warn above nozzle",
            "Setting the nozzle hotter than this asks first. Only hardened nozzles and engineering filaments need it this hot.",
            Page.CONTROLS,
            "Heaters",
            Kind.Number(200.0, 300.0, 5.0, "°C", 270.0),
            keywords = listOf("temperature", "hotend", "hot")
        ),
        SettingDef(
            "pref.controls.bedWarnAbove",
            "Warn above bed",
            "Setting the bed hotter than this asks first.",
            Page.CONTROLS,
            "Heaters",
            Kind.Number(60.0, 100.0, 5.0, "°C", 90.0),
            keywords = listOf("temperature", "plate")
        ),
        SettingDef(
            "pref.controls.extrudeLength",
            "Extrude length",
            "How much filament one press of Feed or Retract moves.",
            Page.CONTROLS,
            "Extruder",
            Kind.Number(1.0, 50.0, 1.0, "mm", 10.0),
            keywords = listOf("filament", "feed", "retract")
        ),
        SettingDef(
            "pref.controls.gcodeConsole",
            "G-code console",
            "Type raw G-code for the printer. It runs exactly what you type, with no checks.",
            Page.CONTROLS,
            "Advanced",
            Kind.Toggle(true),
            advanced = true,
            keywords = listOf("gcode", "terminal", "command", "raw")
        ),
        SettingDef(
            "pref.alerts.minorHours",
            "Show maintenance this early",
            "How many print hours before it's due a maintenance job starts to show on the Device badge.",
            Page.SAFETY,
            "Maintenance alerts",
            Kind.Number(0.0, 200.0, 5.0, "h", 20.0),
            keywords = listOf("reminder", "due", "upkeep")
        ),
        SettingDef(
            "pref.alerts.criticalShare",
            "Hold printing when a job is overdue by",
            "Once a job is overdue by this much of its interval, printing needs three confirmations, the last with “print anyway” typed.",
            Page.SAFETY,
            "Maintenance alerts",
            Kind.Number(0.25, 3.0, 0.25, "× interval", 1.0),
            keywords = listOf("critical", "block")
        ),
        SettingDef(
            "pref.alerts.criticalGate",
            "Hold printing for critical problems",
            "Critical problems need three confirmations before a print, the last with “print anyway” typed. Off, they ask once like serious ones.",
            Page.SAFETY,
            "Before printing",
            Kind.Toggle(true),
            danger = "With this off, a problem that could damage the printer only asks once before printing. You can turn it back on any time.",
            keywords = listOf("critical", "gate", "warning", "block")
        ),
        SettingDef(
            "pref.safety.confirmStop",
            "Ask before stopping a print",
            "Stopping can't be undone; the print can't continue from where it stopped.",
            Page.SAFETY,
            "Before printing",
            Kind.Toggle(true),
            danger = "One tap on Stop will end the print straight away, with no way back.",
            keywords = listOf("cancel", "abort")
        ),
        SettingDef(
            "pref.safety.confirmDeleteFiles",
            "Ask before deleting SD card files",
            "Files deleted from the printer's card are gone for good.",
            Page.SAFETY,
            "Deleting",
            Kind.Toggle(true),
            danger = "Files on the printer's card will be deleted at once, with no undo."
        ),
        SettingDef(
            "pref.safety.confirmClearHistory",
            "Ask before clearing history",
            "Clearing print history can't be undone.",
            Page.SAFETY,
            "Deleting",
            Kind.Toggle(true),
            danger = "History will be cleared at once, with no undo."
        ),
        SettingDef(
            "pref.library.tileSize",
            "Tile size",
            "How big the model tiles are.",
            Page.LIBRARY,
            "Layout",
            Kind.Choice(listOf("small" to "Small", "medium" to "Medium", "large" to "Large"), "medium"),
            keywords = listOf("grid", "thumbnail")
        ),
        SettingDef(
            "pref.library.showFileType",
            "Show file type",
            "A small 3MF or STL label on each tile, shown once the library has more than one kind of file.",
            Page.LIBRARY,
            "Layout",
            Kind.Toggle(true)
        ),
        SettingDef(
            "pref.library.showPrintCount",
            "Show times printed",
            "How often you've printed each model, under its name.",
            Page.LIBRARY,
            "Layout",
            Kind.Toggle(true)
        ),
        SettingDef(
            "pref.library.favoritesFirst",
            "Favorites first",
            "Favorite models come before the rest, whatever the sort.",
            Page.LIBRARY,
            "Order",
            Kind.Toggle(false),
            keywords = listOf("favorites", "star")
        ),
        SettingDef(
            "pref.cad.showHistory",
            "Show the feature history",
            "The list of features down the left of the CAD workspace.",
            Page.CAD,
            "Workspace",
            Kind.Toggle(true),
            keywords = listOf("tree", "browser", "timeline")
        ),
        SettingDef(
            "pref.cad.autoDimensions",
            "Size new shapes",
            "New rectangles get a width and height, and circles a diameter, ready to type over.",
            Page.CAD,
            "Sketch",
            Kind.Toggle(true),
            keywords = listOf("dimension", "constraint", "auto")
        ),
        SettingDef(
            "pref.cad.edgeWidth",
            "Edge width",
            "How thick model edges are drawn.",
            Page.CAD,
            "Display",
            Kind.Number(0.5, 4.0, 0.5, "pt", 1.5),
            advanced = true,
            keywords = listOf("line", "outline")
        ),
        SettingDef(
            "pref.cad.sketchWidth",
            "Sketch line width",
            "How thick sketch lines are drawn in 3D.",
            Page.CAD,
            "Display",
            Kind.Number(1.0, 5.0, 0.5, "pt", 2.5),
            advanced = true
        ),
        SettingDef(
            "pref.performance.batterySaver",
            "Lighter work when Battery Saver is on",
            "While the phone's Battery Saver is on, the camera drops to 5 frames per second. The iPad does the same in Low Power Mode.",
            Page.PERFORMANCE,
            "Battery",
            Kind.Toggle(true),
            keywords = listOf("battery", "power", "low power", "camera")
        ),
        SettingDef(
            "pref.search.typos",
            "Allow typos in search",
            "Searches find close spellings, so \u201Cnozle\u201D finds Nozzle.",
            Page.PERFORMANCE,
            "Search",
            Kind.Toggle(true),
            keywords = listOf("spelling", "fuzzy")
        ),
        SettingDef(
            "pref.playground.traceLift",
            "Lower the bed first by",
            "How far the bed drops before tracing an outline or a drawing, so the nozzle clears the plate.",
            Page.CONTROLS,
            "Playground",
            Kind.Number(2.0, 20.0, 1.0, "mm", 5.0),
            advanced = true,
            keywords = listOf("trace", "draw", "outline", "footprint")
        ),
        SettingDef(
            "pref.playground.traceSpeed",
            "Tracing speed",
            "How fast the toolhead traces outlines and drawings.",
            Page.CONTROLS,
            "Playground",
            Kind.Number(10.0, 150.0, 10.0, "mm/s", 50.0),
            advanced = true
        ),
        SettingDef(
            "pref.playground.musicMaxMinutes",
            "Longest tune",
            "Music on the motors stops after this long.",
            Page.CONTROLS,
            "Playground",
            Kind.Number(1.0, 10.0, 1.0, "min", 3.0),
            advanced = true,
            keywords = listOf("music", "song", "midi")
        ),
        SettingDef(
            "pref.filament.spoolTracking",
            "Count what's left on each roll",
            "Takes each print's filament off the roll it used. Only prints started from this app are counted.",
            Page.FILAMENT,
            "Rolls",
            Kind.Toggle(true),
            keywords = listOf("spool", "roll", "grams", "remaining", "left", "tracker")
        ),
        SettingDef(
            "pref.filament.rollGrams",
            "New roll weight",
            "Filament on a new roll, not counting the spool itself. Most rolls are 1 kg.",
            Page.FILAMENT,
            "Rolls",
            Kind.Number(250.0, 3000.0, 50.0, "g", 1000.0),
            keywords = listOf("spool", "kg")
        ),
        SettingDef(
            "pref.filament.lowGrams",
            "Running low at",
            "A roll with less than this left gets a badge. Under 20 g it also asks before printing.",
            Page.FILAMENT,
            "Rolls",
            Kind.Number(20.0, 500.0, 10.0, "g", 100.0),
            keywords = listOf("spool", "low", "alert", "warning", "empty")
        ),
        SettingDef(
            "pref.filament.costShow",
            "Show print cost",
            "Shows what a print costs on the print screen, from the prices below.",
            Page.FILAMENT,
            "Cost",
            Kind.Toggle(true),
            keywords = listOf("price", "money", "expense")
        ),
        SettingDef(
            "pref.filament.costPerKg",
            "Filament price",
            "What a 1 kg roll costs you, in your own currency.",
            Page.FILAMENT,
            "Cost",
            Kind.Number(0.0, 200.0, 1.0, "$ per kg", 20.0),
            keywords = listOf("price", "money", "spool", "roll")
        ),
        SettingDef(
            "pref.filament.powerPrice",
            "Electricity price",
            "What a kilowatt hour costs you. Leave it at 0 to price filament only.",
            Page.FILAMENT,
            "Cost",
            Kind.Number(0.0, 1.0, 0.01, "per kWh", 0.0),
            advanced = true,
            keywords = listOf("power", "energy", "kwh", "bill")
        ),
        SettingDef(
            "pref.filament.powerWatts",
            "Printer power draw",
            "Average power while printing. A P1S uses roughly 100 to 150 W printing PLA, more with a hot bed.",
            Page.FILAMENT,
            "Cost",
            Kind.Number(30.0, 1000.0, 10.0, "W", 120.0),
            advanced = true,
            keywords = listOf("power", "watts", "energy")
        ),
        SettingDef(
            "pref.filament.purge",
            "Plan purges by color",
            "Purges less between similar colors and more from dark to light, on multicolor prints your PC slices.",
            Page.FILAMENT,
            "Filament saving",
            Kind.Toggle(false),
            keywords = listOf("purge", "flush", "waste", "poop", "multicolor", "multicolor", "ams", "prime")
        ),
        SettingDef(
            "pref.filament.purgeLean",
            "How much to cut",
            "Lean saves the most filament, but a tint of the last color can show at each change.",
            Page.FILAMENT,
            "Filament saving",
            Kind.Choice(listOf("0.2" to "Cautious", "0.5" to "Balanced", "0.8" to "Lean"), "0.5"),
            keywords = listOf("purge", "flush", "aggressive"),
            requires = "pref.filament.purge"
        ),
        SettingDef(
            "pref.filament.purgeInfill",
            "Purge into infill",
            "Uses some purge filament as infill, where nobody sees the mixed color, instead of wasting it.",
            Page.FILAMENT,
            "Filament saving",
            Kind.Toggle(true),
            keywords = listOf("purge", "flush", "infill")
        ),
        SettingDef(
            "pref.filament.purgeSupport",
            "Purge into supports",
            "Same for supports. They come out in mixed colors, which is fine since they're removed.",
            Page.FILAMENT,
            "Filament saving",
            Kind.Toggle(false),
            advanced = true,
            keywords = listOf("purge", "flush", "support")
        ),
        SettingDef(
            "pref.look.textSize",
            "Text size",
            "Makes all text in the app smaller or bigger. Automatic follows the phone's font size.",
            Page.APPEARANCE,
            "Text",
            Kind.Choice(listOf("system" to "Automatic", "small" to "Smaller", "large" to "Larger", "xlarge" to "Largest"), "system"),
            keywords = listOf("font", "size", "big", "small", "zoom", "readable")
        ),
        SettingDef(
            "pref.look.fontStyle",
            "Font",
            "Rounded softens the letters and numbers. Standard is the plain system font.",
            Page.APPEARANCE,
            "Text",
            Kind.Choice(listOf("default" to "Standard", "rounded" to "Rounded"), "default"),
            keywords = listOf("typeface", "rounded", "numbers")
        ),
        SettingDef(
            "pref.look.trueBlack",
            "Pure black in dark mode",
            "Uses black behind everything in dark mode, instead of dark gray.",
            Page.APPEARANCE,
            "Color",
            Kind.Toggle(false),
            keywords = listOf("oled", "black", "dark", "amoled")
        ),
        SettingDef(
            "pref.look.alertColors",
            "Alert colors",
            "Color-blind friendly swaps yellow, orange and red for blue, orange and purple on alert badges.",
            Page.APPEARANCE,
            "Color",
            Kind.Choice(listOf("standard" to "Standard", "safe" to "Color-blind friendly"), "standard"),
            keywords = listOf("color blind", "colorblind", "accessibility", "badge", "red", "green")
        ),
        SettingDef(
            "pref.look.tintStrength",
            "Background tint strength",
            "How strong the color wash is when Background is set to Tinted.",
            Page.APPEARANCE,
            "Color",
            Kind.Number(0.25, 2.0, 0.25, "×", 1.0),
            advanced = true,
            keywords = listOf("tint", "wash", "background")
        ),
        SettingDef(
            "pref.look.sidebarBadges",
            "Badges in the bottom bar",
            "Shows print progress, queue counts and the alert badge on the bottom bar icons.",
            Page.APPEARANCE,
            "Sidebar",
            Kind.Toggle(true),
            keywords = listOf("badge", "count", "progress", "sidebar")
        ),
        SettingDef(
            "pref.look.viewerBackground",
            "3D view background",
            "Behind models in the Library, Explore and Print previews. Takes effect next time a 3D view opens.",
            Page.APPEARANCE,
            "3D views",
            Kind.Choice(listOf("clear" to "Match the app", "dark" to "Dark", "light" to "Light"), "clear"),
            keywords = listOf("viewer", "preview", "model", "background", "scene")
        ),
        SettingDef(
            "pref.look.viewerGrid",
            "Grid on the plate",
            "Lines every 32 mm on the build plate, to judge size.",
            Page.APPEARANCE,
            "3D views",
            Kind.Toggle(true),
            keywords = listOf("grid", "plate", "lines", "bed")
        ),
        SettingDef(
            "pref.look.modelColor",
            "Model color",
            "Filament uses the color the file asks for. Gray shows shape best.",
            Page.APPEARANCE,
            "3D views",
            Kind.Choice(listOf("filament" to "Filament color", "grey" to "Gray", "accent" to "Accent color"), "filament"),
            keywords = listOf("model", "color", "color", "preview")
        ),
        SettingDef(
            "pref.look.cadEdgeColor",
            "Edges",
            "The outline drawn along a body's edges in CAD.",
            Page.APPEARANCE,
            "CAD",
            Kind.Choice(listOf("dark" to "Dark", "light" to "Light", "accent" to "Accent color"), "dark"),
            keywords = listOf("cad", "edge", "outline", "lines")
        ),
        SettingDef(
            "pref.look.cadSelectionColor",
            "Selection",
            "The color of picked faces, edges and points in CAD.",
            Page.APPEARANCE,
            "CAD",
            Kind.Choice(listOf("orange" to "Orange", "accent" to "Accent color", "green" to "Green", "pink" to "Pink"), "orange"),
            keywords = listOf("cad", "select", "highlight", "pick")
        ),
        SettingDef(
            "pref.look.cadSketchColor",
            "Sketch lines",
            "The color of sketches and their dimensions in CAD.",
            Page.APPEARANCE,
            "CAD",
            Kind.Choice(listOf("blue" to "Blue", "accent" to "Accent color", "purple" to "Purple", "teal" to "Teal"), "blue"),
            keywords = listOf("cad", "sketch", "lines", "drawing")
        ),        )
    }
}
