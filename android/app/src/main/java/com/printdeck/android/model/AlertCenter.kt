package com.printdeck.android.model

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import uniffi.p1s_ffi.AlertLevel
import uniffi.p1s_ffi.AlertOrigin
import uniffi.p1s_ffi.AlertPlace
import uniffi.p1s_ffi.IssueAlert
import uniffi.p1s_ffi.StatusSnapshot

/**
 * What needs attention before the next print, worked out by the Rust core
 * from the printer's live status (see evaluate_alerts), as on the iPad.
 */
class AlertCenter(
    private val printer: PrinterModel,
    private val prefs: Prefs,
    private val settings: Settings,
    private val spools: SpoolStore,
    private val maintenance: MaintenanceStore,
    private val history: PrintHistory,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _current = MutableStateFlow<List<IssueAlert>>(emptyList())
    /** Most urgent first. */
    val current: StateFlow<List<IssueAlert>> = _current

    private var hotIdleSince: Long? = null

    /** A print start waiting on the warning gate, shown over the whole app. */
    class GateRequest(val critical: Boolean, val alerts: List<IssueAlert>, internal val answer: kotlinx.coroutines.CompletableDeferred<Boolean>)

    private val _gate = MutableStateFlow<GateRequest?>(null)
    val gate: StateFlow<GateRequest?> = _gate

    /**
     * Call before any print starts. Serious problems ask once; critical ones
     * take three steps. Returns false when the person backs out.
     */
    suspend fun clearToPrint(): Boolean {
        val shown: List<IssueAlert>
        val critical: Boolean
        when (val d = uniffi.p1s_ffi.printGate(_current.value)) {
            is uniffi.p1s_ffi.PrintGate.Clear -> return true
            is uniffi.p1s_ffi.PrintGate.Confirm -> { critical = false; shown = d.alerts }
            is uniffi.p1s_ffi.PrintGate.Critical -> { critical = true; shown = d.alerts }
        }
        // One gate at a time: a second start while one is open is refused.
        if (_gate.value != null) return false
        val req = GateRequest(critical, shown, kotlinx.coroutines.CompletableDeferred())
        _gate.value = req
        val ok = req.answer.await()
        if (ok && critical) prefs.lastOverride = "You printed past a critical warning: ${shown.joinToString(", ") { it.title }}."
        return ok
    }

    /** The gate's answer. Safe to call more than once. */
    fun answer(ok: Boolean) {
        val g = _gate.value ?: return
        _gate.value = null
        g.answer.complete(ok)
    }

    init {
        scope.launch {
            combine(
                combine(printer.status, printer.statusIsCached) { s, cached -> if (cached) null else s },
                combine(prefs.fahrenheit, settings.version, prefs.changes) { _, _, _ -> Unit },
                spools.spools, maintenance.items,
                combine(maintenance.baseHours, history.entries) { _, _ -> Unit },
            ) { live, _, _, _, _ -> live }.collect { live -> recompute(live) }
        }
    }

    private fun recompute(live: StatusSnapshot?) {
        val all = uniffi.p1s_ffi.evaluateAlerts(live, maintenance.due(), thresholds(), demoAlerts) +
            uniffi.p1s_ffi.spoolAlerts(spools.levels) + hotIdleAlerts(live)
        val sorted = all.sortedWith(compareByDescending<IssueAlert> { rank(it.level) }.thenBy { it.id })
        if (sorted.map { it.id to it.level } != _current.value.map { it.id to it.level } ||
            sorted.map { it.why } != _current.value.map { it.why }
        ) _current.value = sorted
    }

    /** Test alerts set in the demo printer's options. Ignored for a real printer. */
    var demoAlerts: List<uniffi.p1s_ffi.DemoAlert>
        get() = if (!printer.isDemo) emptyList() else (prefs.string(DEMO_KEY, "")).split(",").mapNotNull { pair ->
            val parts = pair.split("=", limit = 2)
            if (parts.size != 2 || parts[0].isEmpty()) return@mapNotNull null
            val level = when (parts[1]) { "minor" -> AlertLevel.MINOR; "serious" -> AlertLevel.SERIOUS; "critical" -> AlertLevel.CRITICAL; else -> return@mapNotNull null }
            uniffi.p1s_ffi.DemoAlert(parts[0], level)
        }
        set(v) {
            prefs.set(DEMO_KEY, v.joinToString(",") { "${it.id}=${it.level.name.lowercase()}" })
        }

    /** The safety settings that feed the alerts, as on the iPad. */
    fun thresholds(): uniffi.p1s_ffi.AlertThresholds {
        var t = uniffi.p1s_ffi.defaultAlertThresholds()
        if (settings.has(SettingKey.alertMinorHours)) t = t.copy(minorHoursBefore = settings.double(SettingKey.alertMinorHours).coerceAtLeast(0.0))
        if (settings.has(SettingKey.alertCriticalShare)) t = t.copy(criticalOverdueShare = settings.double(SettingKey.alertCriticalShare).coerceAtLeast(0.1))
        if (settings.has(SettingKey.alertCriticalGate)) t = t.copy(criticalGate = settings.bool(SettingKey.alertCriticalGate))
        return t
    }

    private fun hotIdleAlerts(s: StatusSnapshot?): List<IssueAlert> {
        if (s == null || s.jobActive || ((s.nozzleTarget ?: 0f) <= 0f && (s.bedTarget ?: 0f) <= 0f)) {
            hotIdleSince = null
            return emptyList()
        }
        val since = hotIdleSince ?: System.currentTimeMillis().also { hotIdleSince = it }
        val minutes = ((System.currentTimeMillis() - since) / 60_000).toInt()
        if (minutes < HOT_IDLE_LIMIT) return emptyList()
        val nozzle = (s.nozzleTarget ?: 0f) > 0f
        val what = if (nozzle && (s.bedTarget ?: 0f) > 0f) "The nozzle and bed have" else if (nozzle) "The nozzle has" else "The bed has"
        val temp = Format.temp(if (nozzle) s.nozzleTarget else s.bedTarget, prefs.fahrenheit.value)
        return listOf(
            IssueAlert(
                id = "heater:idle", level = AlertLevel.MINOR, origin = AlertOrigin.PRINTER,
                title = if (nozzle) "Nozzle heater left on" else "Bed heater left on",
                why = "$what been heating ($temp) for $minutes minutes with nothing printing.",
                risk = "Nothing for the print. A heater left on unattended wears the hotend and is a fire risk.",
                fix = "Turn it off on the Controls screen, or start a print.",
                steps = listOf(
                    if (nozzle) "Open Controls and tap Nozzle, then Turn off." else "Open Controls and tap Bed, then Turn off.",
                    "Or start the print you heated it for.",
                ),
                fixedWhen = "The heater shows Off on the Dashboard, and this note goes away.",
                goTo = AlertPlace.CONTROLS, codeNote = "",
            )
        )
    }

    companion object {
        /** The one way the app says what a critical problem does to printing. */
        const val GATE_RULE = "Until it's fixed, starting a print takes three confirmations."
        const val HOT_IDLE_LIMIT = 15
        const val DEMO_KEY = "pref.alerts.demo"

        fun rank(l: AlertLevel) = when (l) {
            AlertLevel.CRITICAL -> 3
            AlertLevel.SERIOUS -> 2
            AlertLevel.MINOR -> 1
        }

        fun name(l: AlertLevel) = when (l) {
            AlertLevel.CRITICAL -> "Critical"
            AlertLevel.SERIOUS -> "Serious"
            AlertLevel.MINOR -> "Minor"
        }
    }
}
