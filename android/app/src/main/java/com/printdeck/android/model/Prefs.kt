package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class Appearance { DARK, LIGHT, SYSTEM }

/** Small settings kept on the phone. The access code is not here: see [SettingsStore]. */
class Prefs(context: Context, private val settings: Settings) {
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

    /** Ask before stopping a print (Settings › Warnings and safety). */
    val confirmStop: StateFlow<Boolean> get() = settings.boolFlow(SettingKey.confirmStop)
    fun setConfirmStop(on: Boolean) = settings.set(SettingKey.confirmStop, on)

    /** Above these (°C) a heater change asks first (Settings › Controls). */
    var nozzleWarnC: Int
        get() = settings.double(SettingKey.nozzleWarnAbove).toInt()
        set(v) = settings.set(SettingKey.nozzleWarnAbove, v.toDouble())
    var bedWarnC: Int
        get() = settings.double(SettingKey.bedWarnAbove).toInt()
        set(v) = settings.set(SettingKey.bedWarnAbove, v.toDouble())

    /** The last time printing went ahead past critical warnings. */
    var lastOverride: String?
        get() = p.getString(K_OVERRIDE, null)
        set(v) = p.edit().putString(K_OVERRIDE, v).apply()

    /** Keep a record of each print (Settings › Print history). */
    var keepHistory: Boolean
        get() = p.getBoolean("pref.history.keep", true)
        set(v) = p.edit().putBoolean("pref.history.keep", v).apply()

    /** Show the model in 3D with a Print button before an Explore print goes (Settings › Print defaults). */
    var previewBeforePrint: Boolean
        get() = p.getBoolean("pref.print.previewExplore", true)
        set(v) = p.edit().putBoolean("pref.print.previewExplore", v).apply()

    /** Ask before downloading and printing from Explore. */
    var confirmExplorePrint: Boolean
        get() = p.getBoolean("pref.print.confirmExplore", false)
        set(v) = p.edit().putBoolean("pref.print.confirmExplore", v).apply()

    /** Remind when a print is due to finish, while the app is away. */
    var notifyWhenDue: Boolean
        get() = p.getBoolean("pref.notify.due", false)
        set(v) = p.edit().putBoolean("pref.notify.due", v).apply()

    /** Any other choice kept by a settings page, by the iPad's key. [changes] bumps on every write. */
    private val _changes = MutableStateFlow(0)
    val changes: StateFlow<Int> = _changes
    fun bool(key: String, default: Boolean) = p.getBoolean(key, default)
    fun string(key: String, default: String) = p.getString(key, default) ?: default
    fun set(key: String, v: Boolean) { p.edit().putBoolean(key, v).apply(); _changes.value++ }
    fun set(key: String, v: String) { p.edit().putString(key, v).apply(); _changes.value++ }
    fun remove(keys: List<String>) { val e = p.edit(); keys.forEach { e.remove(it) }; e.apply(); _changes.value++ }

    private companion object {
        const val K_OVERRIDE = "lastOverride"
        const val K_FAHRENHEIT = "fahrenheit"
        const val K_APPEARANCE = "appearance"
        const val K_DEMO = "demoActive"
    }
}
