package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONArray
import org.json.JSONObject
import uniffi.p1s_ffi.SpoolLevel
import uniffi.p1s_ffi.StatusSnapshot
import kotlin.math.abs

/**
 * The app's own count of filament left on each loaded roll, as on the iPad
 * (Spools.swift). A roll starts at the "new roll" weight when a different
 * filament shows up in a slot, or at the printer's reading for Bambu rolls
 * with a tag. Each print started from this app takes off its slicer's grams:
 * all of it when it finishes, the share printed when it fails or is stopped.
 */
class SpoolStore(context: Context, private val settings: Settings) {
    data class Spool(
        val tray: UInt, val material: String, val colorHex: String, val name: String?,
        val fullGrams: Double, val gramsLeft: Double, val guessed: Boolean,
    )

    private val p = context.getSharedPreferences("spools", Context.MODE_PRIVATE)
    private val _spools = MutableStateFlow<List<Spool>>(emptyList())
    val spools: StateFlow<List<Spool>> = _spools
    private var pending: Pair<Long, Map<UInt, Double>>? = null

    init { load() }

    val enabled get() = settings.bool(SettingKey.spoolTracking)

    fun sync(s: StatusSnapshot?) {
        if (!enabled || s == null || !s.hasData) return
        val trays = s.ams.flatMap { it.trays } + listOfNotNull(s.externalSpool)
        val list = _spools.value.toMutableList()
        var changed = false
        for (t in trays.filter { it.loaded }) {
            val material = t.material ?: "Filament"
            val hex = (t.colorHex ?: "").uppercase()
            val i = list.indexOfFirst { it.tray == t.index }
            if (i >= 0) {
                val cur = list[i]
                if (cur.material == material && cur.colorHex == hex) {
                    t.remainingPercent?.let { pct ->
                        val g = cur.fullGrams * pct.toDouble() / 100
                        if (abs(g - cur.gramsLeft) >= 1) { list[i] = cur.copy(gramsLeft = g, guessed = false); changed = true }
                    }
                    continue
                }
                list.removeAt(i)
            }
            val full = settings.double(SettingKey.spoolRollGrams)
            val left = t.remainingPercent?.let { full * it.toDouble() / 100 } ?: full
            list += Spool(t.index, material, hex, t.name, full, left, t.remainingPercent == null)
            changed = true
        }
        if (changed) { _spools.value = list.sortedBy { it.tray }; save() }
    }

    /** A print started here whose filament hasn't come off its rolls yet. */
    val hasPending get() = pending != null

    fun spool(tray: UInt) = _spools.value.firstOrNull { it.tray == tray }

    fun set(tray: UInt, gramsLeft: Double, fullGrams: Double? = null) = edit(tray) {
        val full = fullGrams?.coerceAtLeast(1.0) ?: it.fullGrams
        it.copy(fullGrams = full, gramsLeft = gramsLeft.coerceIn(0.0, full), guessed = false)
    }

    fun refill(tray: UInt) = edit(tray) { it.copy(gramsLeft = it.fullGrams, guessed = false) }

    /** A print started from this app: grams per tray, from its slicer. */
    fun noteStart(grams: Map<UInt, Double>) {
        if (!enabled) return
        val clean = grams.filter { it.value.isFinite() && it.value > 0 }
        pending = if (clean.isEmpty()) null else System.currentTimeMillis() to clean
        save()
    }

    /** A job ended; [share] is how much of it printed, 0 to 1. */
    fun noteEnd(share: Double) {
        val (noted, grams) = pending ?: return
        pending = null
        if (enabled && System.currentTimeMillis() - noted < 2 * 86_400_000L) {
            val s = (if (share.isFinite()) share else 0.0).coerceIn(0.0, 1.0)
            _spools.value = _spools.value.map { sp ->
                val g = grams[sp.tray] ?: return@map sp
                sp.copy(gramsLeft = (sp.gramsLeft - g * s).coerceAtLeast(0.0), guessed = false)
            }
        }
        save()
    }

    fun label(s: Spool): String {
        val slot = if (s.tray == 254u) "External spool" else "AMS slot ${s.tray % 4u + 1u}"
        return "$slot, ${s.name ?: s.material}"
    }

    val levels: List<SpoolLevel>
        get() {
            if (!enabled) return emptyList()
            val low = settings.double(SettingKey.spoolLowGrams)
            return _spools.value.map { SpoolLevel(it.tray, label(it), it.gramsLeft, low) }
        }

    fun forgetAll() { _spools.value = emptyList(); pending = null; save() }

    private fun edit(tray: UInt, f: (Spool) -> Spool) {
        _spools.value = _spools.value.map { if (it.tray == tray) f(it) else it }
        save()
    }

    private fun save() {
        val arr = JSONArray()
        _spools.value.forEach {
            arr.put(JSONObject().put("tray", it.tray.toLong()).put("material", it.material).put("colorHex", it.colorHex)
                .put("name", it.name ?: JSONObject.NULL).put("full", it.fullGrams).put("left", it.gramsLeft).put("guessed", it.guessed))
        }
        val o = JSONObject().put("spools", arr)
        pending?.let { (t, g) ->
            o.put("pendingAt", t).put("pending", JSONObject().apply { g.forEach { (k, v) -> put(k.toString(), v) } })
        }
        p.edit().putString("spools.v1", o.toString()).apply()
    }

    private fun load() {
        val raw = p.getString("spools.v1", null) ?: return
        runCatching {
            val o = JSONObject(raw)
            val arr = o.getJSONArray("spools")
            _spools.value = (0 until arr.length()).map { i ->
                val s = arr.getJSONObject(i)
                Spool(s.getLong("tray").toUInt(), s.getString("material"), s.getString("colorHex"),
                    s.optString("name").takeIf { !s.isNull("name") }, s.getDouble("full"), s.getDouble("left"), s.getBoolean("guessed"))
            }
            if (o.has("pending")) {
                val g = o.getJSONObject("pending")
                pending = o.getLong("pendingAt") to g.keys().asSequence().associate { it.toUInt() to g.getDouble(it) }
            }
        }
    }
}

/** What a print costs, from Settings › Filament and cost. */
object PrintCost {
    fun estimate(settings: Settings, grams: Double?, minutes: UInt?): Double? {
        if (!settings.bool(SettingKey.costShow)) return null
        var total = 0.0
        var any = false
        if (grams != null && grams.isFinite() && grams > 0) {
            total += grams / 1000 * settings.double(SettingKey.costPerKg); any = true
        }
        val kWh = settings.double(SettingKey.powerPrice)
        if (minutes != null && kWh > 0) {
            total += minutes.toDouble() / 60 * settings.double(SettingKey.powerWatts) / 1000 * kWh; any = true
        }
        return if (any) total else null
    }

    fun text(value: Double): String = java.text.NumberFormat.getCurrencyInstance().format(value)
}
