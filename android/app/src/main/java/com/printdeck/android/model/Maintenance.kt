package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONArray
import org.json.JSONObject

/**
 * Print-hour upkeep for the P1S, following Bambu's maintenance wiki, as on the
 * iPad: each task has an interval in print hours and remembers the hour count
 * when it was last done. Print hours come from this phone's print history,
 * plus the hours the user adds from the printer's screen.
 */
class MaintenanceStore(context: Context, private val history: PrintHistory) {
    data class Item(
        val id: String, val title: String, val detail: String,
        val intervalHours: Double, val doneAtHours: Double, val doneOn: Long?,
    )

    private val p = context.getSharedPreferences("maintenance", Context.MODE_PRIVATE)
    private val _items = MutableStateFlow(DEFAULTS)
    val items: StateFlow<List<Item>> = _items
    private val _baseHours = MutableStateFlow(0.0)
    /** Hours printed before this phone kept a history. */
    val baseHours: StateFlow<Double> = _baseHours

    init { load() }

    val printHours: Double
        get() = _baseHours.value + history.entries.value.sumOf { e ->
            val d = e.durationMs ?: return@sumOf 0.0
            if (d <= 0 || d >= 14 * 86_400_000L) 0.0 else d / 3_600_000.0
        }

    fun hoursLeft(item: Item) = item.intervalHours - (printHours - item.doneAtHours)
    val dueCount get() = _items.value.count { hoursLeft(it) <= 0 }

    fun setBaseHours(h: Double) { _baseHours.value = h.coerceIn(0.0, 20_000.0); save() }

    fun markDone(id: String) = change(id) { it.copy(doneAtHours = printHours, doneOn = System.currentTimeMillis()) }
    fun restoreDone(id: String, atHours: Double, on: Long?) = change(id) { it.copy(doneAtHours = atHours, doneOn = on) }
    fun setInterval(id: String, hours: Double) { if (hours >= 10) change(id) { it.copy(intervalHours = hours) } }

    fun reset() {
        val now = printHours
        _items.value = DEFAULTS.map { it.copy(doneAtHours = now, doneOn = System.currentTimeMillis()) }
        save()
    }

    /** The tasks as the alert rules take them. */
    fun due(): List<uniffi.p1s_ffi.MaintenanceDue> = _items.value.map {
        uniffi.p1s_ffi.MaintenanceDue(it.id, it.title, it.detail, it.intervalHours, hoursLeft(it))
    }

    private fun change(id: String, f: (Item) -> Item) {
        _items.value = _items.value.map { if (it.id == id) f(it) else it }
        save()
    }

    private fun load() {
        val raw = p.getString("v1", null) ?: return
        runCatching {
            val o = JSONObject(raw)
            val arr = o.getJSONArray("items")
            val saved = (0 until arr.length()).map { i ->
                val j = arr.getJSONObject(i)
                Item(j.getString("id"), j.getString("title"), j.getString("detail"),
                    j.getDouble("interval"), j.getDouble("doneAt"), if (j.has("doneOn")) j.getLong("doneOn") else null)
            }
            // Keep saved tasks and add any new defaults from an app update.
            _items.value = saved + DEFAULTS.filter { d -> saved.none { it.id == d.id } }
            _baseHours.value = o.optDouble("base", 0.0)
        }
    }

    private fun save() {
        val arr = JSONArray()
        _items.value.forEach { i ->
            arr.put(JSONObject().put("id", i.id).put("title", i.title).put("detail", i.detail)
                .put("interval", i.intervalHours).put("doneAt", i.doneAtHours).apply { i.doneOn?.let { put("doneOn", it) } })
        }
        p.edit().putString("v1", JSONObject().put("items", arr).put("base", _baseHours.value).toString()).apply()
    }

    companion object {
        val DEFAULTS = listOf(
            Item("rods", "Clean and oil the carbon rods", "Wipe the X and Y rods with a dry cloth, then a thin coat of the supplied oil.", 200.0, 0.0, null),
            Item("screws", "Grease the Z lead screws", "Clean off the old grease and add a little of the supplied lubricant.", 200.0, 0.0, null),
            Item("nozzle", "Check the nozzle and hotend", "Look for wear, clogs and leaks around the heater block.", 200.0, 0.0, null),
            Item("gears", "Clean the extruder gears", "Brush out filament dust from the drive gears.", 200.0, 0.0, null),
            Item("belts", "Check belt tension", "Run the belt tension routine from the printer's screen.", 500.0, 0.0, null),
            Item("filter", "Replace the carbon filter", "Matters most when you print ABS or ASA.", 720.0, 0.0, null),
            Item("feeders", "Clean the AMS feeders", "Clear dust from the feeder rollers and the PTFE tubes.", 500.0, 0.0, null),
            Item("fans", "Clean the fans", "Blow out the part fan, aux fan and chamber fan.", 500.0, 0.0, null),
        )
    }
}
