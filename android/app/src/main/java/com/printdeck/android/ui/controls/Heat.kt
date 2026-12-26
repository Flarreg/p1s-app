package com.printdeck.android.ui.controls

import com.printdeck.android.PrintDeckApp
import uniffi.p1s_ffi.Tray

data class PreheatPreset(val name: String, val nozzle: Int, val bed: Int) {
    companion object {
        val all = listOf(
            PreheatPreset("PLA", 220, 55),
            PreheatPreset("PETG", 250, 70),
            PreheatPreset("ABS", 260, 90),
            PreheatPreset("ASA", 260, 95),
            PreheatPreset("TPU", 230, 35),
        )

        /** The loaded filament's own range (its middle) when the printer gives one, else the preset for its material. */
        fun forLoaded(tray: Tray?): PreheatPreset? {
            if (tray == null || !tray.loaded) return null
            val material = tray.material?.uppercase() ?: return null
            val base = all.firstOrNull { material.startsWith(it.name) }
            val lo = tray.nozzleTempMin?.toInt()
            val hi = tray.nozzleTempMax?.toInt()
            if (lo != null && hi != null && hi >= lo && lo > 0) {
                return PreheatPreset("Loaded ${tray.material ?: material}", minOf((lo + hi) / 2, 300), base?.bed ?: 55)
            }
            return base?.let { PreheatPreset("Loaded ${it.name}", it.nozzle, it.bed) }
        }
    }
}

/** A heater change above the warning point, waiting for a yes. */
class HeatRequest(val title: String, val celsius: Int, val warnAbove: Int, val send: () -> Unit)

/** Sets a heater, or asks first when it's above the warning point set in Settings. */
fun heatOrAsk(app: PrintDeckApp, nozzle: Boolean, celsius: Int, jobActive: Boolean, ask: (HeatRequest) -> Unit) {
    val printer = app.printer
    val title = if (nozzle) "Nozzle" else "Bed"
    val send = {
        val label = if (celsius == 0) "$title off" else "$title target"
        printer.perform(label, success = if (celsius == 0) "$title heater off" else null) {
            if (nozzle) it.setNozzleTemp(celsius.toUShort()) else it.setBedTemp(celsius.toUShort())
        }
    }
    val warn = if (nozzle) app.prefs.nozzleWarnC else app.prefs.bedWarnC
    if (celsius > warn) ask(HeatRequest(title, celsius, warn, send)) else send()
}
