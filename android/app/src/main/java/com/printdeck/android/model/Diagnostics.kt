package com.printdeck.android.model

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * What the app can find out about its own crashes, kept on the phone and
 * shown in Settings › Diagnostics, as on the iPad. Three sources, the
 * Android counterparts of the iPad's:
 * - Android's own record of why the app's process ended last time
 *   (ApplicationExitInfo: crashes, native crashes, "not responding", killed
 *   for memory), read at the next launch, as the iPad reads MetricKit.
 * - Crashes in the app's own code, written with the stack as they happen.
 * - A short log of what the app was doing, line by line so it survives a
 *   crash, and a marker set while the app is in front: still set at launch
 *   means the last session ended without closing normally.
 */
object Diagnostics {
    data class Report(val file: File, val date: Long, val title: String)

    private lateinit var dir: File
    private var started = false
    private var lines = 0
    private const val MAX_LINES = 400
    private val stamp get() = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
    private val logFile get() = File(dir, "session.log")
    private val marker get() = File(dir, "running")

    @Synchronized
    fun start(context: Context) {
        if (started) return
        started = true
        dir = File(context.filesDir, "diagnostics").apply { mkdirs() }
        if (marker.exists() && logFile.exists()) {
            val previous = logFile.readText()
            val last = previous.lineSequence().lastOrNull { it.isNotBlank() } ?: "nothing logged"
            write("stopped-$stamp.txt", "The app stopped while it was open, without closing normally. This is a crash or Android ending the app for using too much memory.\n\nLast step: $last\n\nWhat the app was doing:\n$previous")
        }
        logFile.writeText("")
        lines = 0
        readExitReasons(context)
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            runCatching {
                write("crash-$stamp.txt", "The app crashed: ${e.javaClass.simpleName}: ${e.message}\n\nThread: ${t.name}\n\n${e.stackTraceToString()}\n\nWhat the app was doing:\n${currentLog}")
                marker.delete()
            }
            previous?.uncaughtException(t, e)
        }
        note("Launched, version ${runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"}")
    }

    /** Android keeps why each of the app's last processes ended; new ones become reports. */
    private fun readExitReasons(context: Context) {
        if (Build.VERSION.SDK_INT < 30) return
        val am = context.getSystemService(ActivityManager::class.java) ?: return
        val prefs = context.getSharedPreferences("diagnostics", Context.MODE_PRIVATE)
        val seen = prefs.getLong("lastExit", 0L)
        val exits = runCatching { am.getHistoricalProcessExitReasons(context.packageName, 0, 10) }.getOrDefault(emptyList())
        var newest = seen
        exits.filter { it.timestamp > seen }.forEach { e ->
            newest = maxOf(newest, e.timestamp)
            val what = when (e.reason) {
                ApplicationExitInfo.REASON_CRASH -> "Crashed"
                ApplicationExitInfo.REASON_CRASH_NATIVE -> "Crashed in native code (Rust core or a system library)"
                ApplicationExitInfo.REASON_ANR -> "Stopped responding"
                ApplicationExitInfo.REASON_LOW_MEMORY -> "Ended by Android to free memory"
                ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "Ended by Android for using too much"
                else -> null
            } ?: return@forEach
            val trace = runCatching { e.traceInputStream?.bufferedReader()?.use { it.readText().take(200_000) } }.getOrNull()
            write("exit-${e.timestamp}.txt", "$what. ${e.description ?: ""}\n\nWhen: ${Date(e.timestamp)}\nMemory in use: ${e.pss / 1024} MB\n\n${trace ?: "Android kept no trace for this one."}")
        }
        prefs.edit().putLong("lastExit", newest).apply()
    }

    /** The app is in front (marker set) or in the background (cleared). */
    fun setForeground(on: Boolean) {
        if (!started) return
        runCatching { if (on) marker.writeText("1") else marker.delete() }
    }

    /** A line in this session's log. Never file contents or passwords. */
    @Synchronized
    fun note(text: String) {
        if (!started) return
        runCatching {
            if (lines >= MAX_LINES) {
                val keep = logFile.readLines().takeLast(MAX_LINES / 2)
                logFile.writeText(keep.joinToString("\n", postfix = "\n"))
                lines = keep.size
            }
            logFile.appendText("${SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())} $text\n")
            lines++
        }
    }

    val currentLog: String get() = if (started) runCatching { logFile.readText() }.getOrDefault("") else ""

    val reports: List<Report>
        get() = if (!started) emptyList() else dir.listFiles().orEmpty()
            .filter { it.name.endsWith(".txt") }
            .map { f -> Report(f, f.lastModified(), runCatching { f.useLines { it.firstOrNull() } }.getOrNull()?.take(120) ?: f.name) }
            .sortedByDescending { it.date }

    fun delete(r: Report) { r.file.delete() }
    fun deleteAll() { reports.forEach { it.file.delete() } }

    private fun write(name: String, text: String) { runCatching { File(dir, name).writeText(text) } }
}
