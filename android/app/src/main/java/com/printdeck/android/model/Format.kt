package com.printdeck.android.model

import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.PrintSpeed
import java.text.DateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToLong

/** The same wording and units as the iPad's Format. Printer temperatures are always Celsius. */
object Format {
    /** A whole number for display: NaN, infinity and out-of-range values give 0 or the nearest end. */
    fun whole(x: Double): Long = if (!x.isFinite()) 0 else x.roundToLong()
    fun whole(x: Float): Long = whole(x.toDouble())

    fun display(celsius: Float, fahrenheit: Boolean): Float = if (fahrenheit) celsius * 9 / 5 + 32 else celsius
    fun unit(fahrenheit: Boolean) = if (fahrenheit) "°F" else "°C"

    fun temp(value: Float?, fahrenheit: Boolean): String =
        if (value == null) "–" else "${whole(display(value, fahrenheit))}${unit(fahrenheit)}"

    fun tempWithTarget(value: Float?, target: Float?, fahrenheit: Boolean): String =
        if (target == null || target <= 0f) temp(value, fahrenheit)
        else "${temp(value, fahrenheit)} / ${whole(display(target, fahrenheit))}${unit(fahrenheit)}"

    /** The AMS counts 1 as the wettest and 5 as the driest, so only the word is shown. */
    fun humidity(level: Int): String = when {
        level <= 1 -> "Wet"
        level == 2 -> "Damp"
        level == 3 -> "Fair"
        else -> "Dry"
    }

    /** The printer's "-48dBm" as "Strong · −48 dBm". */
    fun wifi(raw: String?): String? {
        raw ?: return null
        val dbm = raw.replace("dBm", "").trim().toIntOrNull() ?: return raw
        val word = when {
            dbm >= -55 -> "Strong"
            dbm >= -70 -> "Good"
            dbm >= -80 -> "Weak"
            else -> "Very weak"
        }
        return "$word · ${if (dbm < 0) "−" else ""}${abs(dbm)} dBm"
    }

    fun duration(minutes: UInt?): String {
        minutes ?: return "–"
        val h = minutes.toInt() / 60
        val m = minutes.toInt() % 60
        if (h == 0) return "$m min"
        return if (m == 0) "$h h" else "$h h $m min"
    }

    fun finishTime(minutes: UInt?, locale: Locale = Locale.getDefault()): String? {
        if (minutes == null || minutes.toInt() <= 0) return null
        val date = Date(System.currentTimeMillis() + minutes.toLong() * 60_000)
        val now = Calendar.getInstance()
        val then = Calendar.getInstance().apply { time = date }
        val sameDay = now.get(Calendar.YEAR) == then.get(Calendar.YEAR) && now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
        val time = DateFormat.getTimeInstance(DateFormat.SHORT, locale).format(date)
        if (sameDay) return time
        val day = java.text.SimpleDateFormat("EEE", locale).format(date)
        return "$day $time"
    }

    /** File sizes as the phone's Files app shows them. */
    fun bytes(v: Long): String = when {
        v >= 1_000_000_000 -> "%.1f GB".format(v / 1e9)
        v >= 1_000_000 -> "%.1f MB".format(v / 1e6)
        v >= 1_000 -> "%.0f KB".format(v / 1e3)
        else -> "$v bytes"
    }

    fun percent(value: UByte?): String = if (value == null) "–" else "$value%"

    fun speed(speed: PrintSpeed): String = when (speed) {
        PrintSpeed.SILENT -> "Silent"
        PrintSpeed.STANDARD -> "Standard"
        PrintSpeed.SPORT -> "Sport"
        PrintSpeed.LUDICROUS -> "Ludicrous"
    }

    fun connection(state: ConnectionState): String = when (state) {
        is ConnectionState.Connecting -> "Connecting…"
        is ConnectionState.Connected -> "Connected"
        is ConnectionState.Reconnecting -> if (state.attempt > 1u) "Reconnecting (try ${state.attempt})…" else "Reconnecting…"
        is ConnectionState.WrongAccessCode -> "Wrong access code"
        is ConnectionState.CertificateChanged -> "Printer identity changed"
        is ConnectionState.Closed -> "Not connected"
    }

    /** RRGGBB or RRGGBBAA, with or without #, as an ARGB int. */
    fun color(hex: String?): Int? {
        val raw = hex?.trim('#', ' ') ?: return null
        if (raw.length != 6 && raw.length != 8) return null
        val v = raw.take(6).toLongOrNull(16) ?: return null
        return (0xFF000000 or v).toInt()
    }
}
