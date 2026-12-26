package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class Appearance { DARK, LIGHT, SYSTEM }

/** Small settings kept on the phone. The access code is not here: see [SettingsStore]. */
class Prefs(context: Context) {
    private val p = context.getSharedPreferences("prefs", Context.MODE_PRIVATE)

    private val _fahrenheit = MutableStateFlow(p.getBoolean(K_FAHRENHEIT, true))
    val fahrenheit: StateFlow<Boolean> = _fahrenheit
    fun setFahrenheit(on: Boolean) { p.edit().putBoolean(K_FAHRENHEIT, on).apply(); _fahrenheit.value = on }

    private val _appearance = MutableStateFlow(
        runCatching { Appearance.valueOf(p.getString(K_APPEARANCE, null) ?: "DARK") }.getOrDefault(Appearance.DARK)
    )
    val appearance: StateFlow<Appearance> = _appearance
    fun setAppearance(a: Appearance) { p.edit().putString(K_APPEARANCE, a.name).apply(); _appearance.value = a }

    var demoActive: Boolean
        get() = p.getBoolean(K_DEMO, false)
        set(v) = p.edit().putBoolean(K_DEMO, v).apply()

    /** Ask before stopping a print. On unless the person turns it off. */
    private val _confirmStop = MutableStateFlow(p.getBoolean(K_CONFIRM_STOP, true))
    val confirmStop: StateFlow<Boolean> = _confirmStop
    fun setConfirmStop(on: Boolean) { p.edit().putBoolean(K_CONFIRM_STOP, on).apply(); _confirmStop.value = on }

    /** Above these (°C) a heater change asks first. The iPad's defaults. */
    var nozzleWarnC: Int
        get() = p.getInt(K_NOZZLE_WARN, 270)
        set(v) = p.edit().putInt(K_NOZZLE_WARN, v).apply()
    var bedWarnC: Int
        get() = p.getInt(K_BED_WARN, 90)
        set(v) = p.edit().putInt(K_BED_WARN, v).apply()

    /** The last time printing went ahead past critical warnings. */
    var lastOverride: String?
        get() = p.getString(K_OVERRIDE, null)
        set(v) = p.edit().putString(K_OVERRIDE, v).apply()

    /** Print options remembered from the last print. */
    fun printOption(key: String, default: Boolean) = p.getBoolean("print.$key", default)
    fun setPrintOption(key: String, on: Boolean) = p.edit().putBoolean("print.$key", on).apply()

    private companion object {
        const val K_OVERRIDE = "lastOverride"
        const val K_FAHRENHEIT = "fahrenheit"
        const val K_APPEARANCE = "appearance"
        const val K_DEMO = "demoActive"
        const val K_CONFIRM_STOP = "confirmStop"
        const val K_NOZZLE_WARN = "nozzleWarnC"
        const val K_BED_WARN = "bedWarnC"
    }
}
