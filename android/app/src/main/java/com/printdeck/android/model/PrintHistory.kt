package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import uniffi.p1s_ffi.JobState
import uniffi.p1s_ffi.StatusSnapshot
import java.io.File
import java.util.UUID

/**
 * A record of every print this phone watched, as on the iPad
 * (PrintHistory.swift). A job begins when the printer reports preparing or
 * printing with a job name, and ends when it reports finished, failed or
 * idle. The job in progress is saved too, so closing the app mid-print keeps
 * the right start time.
 */
class PrintHistory(context: Context, private val keep: () -> Boolean, private val spools: SpoolStore) {
    enum class Outcome(val title: String) { FINISHED("Finished"), FAILED("Failed"), CANCELLED("Canceled") }

    data class Entry(
        val id: String = UUID.randomUUID().toString(),
        val name: String,
        /** Null when the app first saw the job part-way through. */
        val started: Long?,
        val ended: Long,
        val outcome: Outcome,
        val totalLayers: UInt?,
        val errorCode: String?,
    ) {
        val durationMs get() = started?.let { ended - it }
    }

    private data class Active(val name: String, val started: Long?, val totalLayers: UInt?)

    private val file = File(context.filesDir, "print-history.json")
    private val _entries = MutableStateFlow<List<Entry>>(emptyList())
    /** Newest first. */
    val entries: StateFlow<List<Entry>> = _entries
    private var active: Active? = null
    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writeLock = Mutex()

    init { load() }

    fun observe(previous: StatusSnapshot?, current: StatusSnapshot) {
        if (!current.hasData || !keep()) return
        if (isPrinterRoutine(current)) return
        val running = current.state in RUNNING
        val name = current.jobName
        if (running && !name.isNullOrEmpty()) {
            val open = active
            if (open?.name != name) {
                if (open != null) close(open, Outcome.CANCELLED, null)
                val sawStart = (previous?.let { it.state !in RUNNING } ?: false) || current.state == JobState.PREPARING
                active = Active(name, if (sawStart) System.currentTimeMillis() else null, current.totalLayers)
                save()
            } else if (open.totalLayers == null && current.totalLayers != null) {
                active = open.copy(totalLayers = current.totalLayers)
                save()
            }
            return
        }
        val open = active ?: return
        when (current.state) {
            JobState.FINISHED -> { close(open, Outcome.FINISHED, null); spools.noteEnd(1.0) }
            JobState.FAILED -> {
                close(open, if (current.errorCode == null) Outcome.CANCELLED else Outcome.FAILED, current.errorCode)
                spools.noteEnd(share(previous, current))
            }
            JobState.IDLE -> { close(open, Outcome.CANCELLED, null); spools.noteEnd(share(previous, current)) }
            else -> Unit
        }
    }

    private fun share(previous: StatusSnapshot?, current: StatusSnapshot): Double {
        val pct = current.percent?.toInt()?.takeIf { it > 0 } ?: previous?.percent?.toInt() ?: 0
        return pct / 100.0
    }

    private fun close(job: Active, outcome: Outcome, errorCode: String?) {
        val e = Entry(name = job.name, started = job.started, ended = System.currentTimeMillis(), outcome = outcome,
            totalLayers = job.totalLayers, errorCode = errorCode)
        _entries.value = (listOf(e) + _entries.value).take(LIMIT)
        active = null
        save()
    }

    /** For the emulator tests: put finished entries in without a real print. */
    fun addForTest(list: List<Entry>) { _entries.value = (list + _entries.value).sortedByDescending { it.ended }; save() }
    fun delete(ids: Set<String>) { _entries.value = _entries.value.filter { it.id !in ids }; save() }
    fun clear() { _entries.value = emptyList(); active = null; save() }

    data class Summary(val count: Int, val finished: Int, val printTimeMs: Long, val successRate: Double?)

    fun summary(list: List<Entry>): Summary {
        val finished = list.count { it.outcome == Outcome.FINISHED }
        val failed = list.count { it.outcome == Outcome.FAILED }
        val judged = finished + failed
        return Summary(list.size, finished, list.sumOf { it.durationMs ?: 0 }, if (judged > 0) finished.toDouble() / judged else null)
    }

    private fun save() {
        val entries = _entries.value
        val act = active
        io.launch {
            writeLock.withLock {
                val arr = JSONArray()
                entries.forEach {
                    arr.put(JSONObject().put("id", it.id).put("name", it.name).put("started", it.started ?: JSONObject.NULL)
                        .put("ended", it.ended).put("outcome", it.outcome.name)
                        .put("layers", it.totalLayers?.toLong() ?: JSONObject.NULL).put("error", it.errorCode ?: JSONObject.NULL))
                }
                val o = JSONObject().put("entries", arr)
                act?.let { o.put("active", JSONObject().put("name", it.name).put("started", it.started ?: JSONObject.NULL)
                    .put("layers", it.totalLayers?.toLong() ?: JSONObject.NULL)) }
                val tmp = File(file.parentFile, file.name + ".tmp")
                runCatching { tmp.writeText(o.toString()); tmp.renameTo(file) }
            }
        }
    }

    private fun load() {
        runCatching {
            val o = JSONObject(file.readText())
            val arr = o.getJSONArray("entries")
            _entries.value = (0 until arr.length()).map { i ->
                val e = arr.getJSONObject(i)
                Entry(e.getString("id"), e.getString("name"), if (e.isNull("started")) null else e.getLong("started"),
                    e.getLong("ended"), Outcome.valueOf(e.getString("outcome")),
                    if (e.isNull("layers")) null else e.getLong("layers").toUInt(), if (e.isNull("error")) null else e.getString("error"))
            }
            o.optJSONObject("active")?.let {
                active = Active(it.getString("name"), if (it.isNull("started")) null else it.getLong("started"),
                    if (it.isNull("layers")) null else it.getLong("layers").toUInt())
            }
        }
    }

    companion object {
        const val LIMIT = 400
        private val RUNNING = setOf(JobState.PREPARING, JobState.PRINTING, JobState.PAUSED)
        private val ROUTINES = listOf("auto_cali_for_user_param", "auto_pa_line_calib_mode", "pa_line_calib_mode", "pa_pattern_calib_mode")

        /** Calibration and self-test jobs: firmware G-code under /usr/, or calibration names. */
        fun isPrinterRoutine(s: StatusSnapshot): Boolean {
            if (s.gcodeFile?.startsWith("/usr/") == true) return true
            val n = s.jobName?.lowercase() ?: return false
            return ROUTINES.any { n.startsWith(it) }
        }
    }
}
