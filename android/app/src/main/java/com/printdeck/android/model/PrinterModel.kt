package com.printdeck.android.model

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.CameraObserver
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.JobState
import uniffi.p1s_ffi.DemoEvent
import uniffi.p1s_ffi.DemoPace
import uniffi.p1s_ffi.P1sException
import uniffi.p1s_ffi.PrinterObserver
import uniffi.p1s_ffi.PrinterSession
import uniffi.p1s_ffi.PrinterSettings
import uniffi.p1s_ffi.StatusSnapshot
import java.io.File

/** A message at the bottom of the screen after a command. */
/** The job this app last sent, for Skip parts and Follow in 3D: the file itself, or a library model. */
class SentJob(val name: String, val bytes: ByteArray?, val libraryId: String?, val plate: UInt)

data class Banner(val text: String, val isError: Boolean, val undo: java.util.UUID? = null, val id: Long = System.nanoTime())

/**
 * Owns the Rust [PrinterSession] and turns its callbacks into state the
 * screens observe. The same job as the iPad's PrinterModel.
 */
class PrinterModel(
    private val context: Context,
    private val prefs: Prefs,
    private val store: SettingsStore,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _status = MutableStateFlow<StatusSnapshot?>(null)
    val status: StateFlow<StatusSnapshot?> = _status

    /** The status shown came from the last run, not from the printer yet. */
    private val _statusIsCached = MutableStateFlow(false)
    val statusIsCached: StateFlow<Boolean> = _statusIsCached

    private val _connection = MutableStateFlow<ConnectionState>(ConnectionState.Closed)
    val connection: StateFlow<ConnectionState> = _connection

    private val _settings = MutableStateFlow<PrinterSettings?>(null)
    val settings: StateFlow<PrinterSettings?> = _settings

    private val _startingDemo = MutableStateFlow(false)
    val startingDemo: StateFlow<Boolean> = _startingDemo

    private val _banner = MutableStateFlow<Banner?>(null)
    val banner: StateFlow<Banner?> = _banner

    /** The command on its way, for the spinner on its button. */
    private val _pending = MutableStateFlow<String?>(null)
    val pending: StateFlow<String?> = _pending

    private val _cameraFrame = MutableStateFlow<ByteArray?>(null)
    val cameraFrame: StateFlow<ByteArray?> = _cameraFrame
    private val _cameraError = MutableStateFlow<String?>(null)
    val cameraError: StateFlow<String?> = _cameraError

    private var session: PrinterSession? = null
    /** The open session, for the library and queue. */
    val currentSession: PrinterSession? get() = session
    private val _lastSent = MutableStateFlow<SentJob?>(null)
    val lastSent: StateFlow<SentJob?> = _lastSent
    fun noteSent(job: SentJob) { _lastSent.value = job }

    /** Called on the main thread with the last report and the new one. */
    var onStatusChange: ((StatusSnapshot?, StatusSnapshot) -> Unit)? = null
    private var lastCacheSave = 0L
    private var bannerJob: Job? = null

    init {
        if (prefs.demoActive) {
            _startingDemo.value = true
            scope.launch { startDemo() }
        } else {
            _settings.value = store.load()
            _settings.value?.let { connect(it) }
        }
        loadCachedStatus()
        watchNetwork()
    }

    val isConfigured: Boolean get() = _settings.value != null || _startingDemo.value
    val isDemo: Boolean get() = _settings.value?.let { uniffi.p1s_ffi.isDemoPrinter(it.serial) } ?: _startingDemo.value

    /** The real printer's details: the ones in use, or saved while the demo runs. */
    val savedPrinter: PrinterSettings? get() = if (isDemo) store.load() else _settings.value

    // Connection

    fun connect(newSettings: PrinterSettings) {
        disconnect()
        _settings.value = newSettings
        loadCachedStatus()
        try {
            val s = PrinterSession(newSettings)
            s.setObserver(Bridge())
            session = s
            _connection.value = s.connection()
        } catch (e: Exception) {
            _connection.value = ConnectionState.Closed
            show(e)
        }
    }

    /** Checks the details, saves them and connects. Throws if they're not right. */
    fun save(newSettings: PrinterSettings) {
        uniffi.p1s_ffi.validateSettings(newSettings)
        var s = newSettings
        // A different printer: trust its certificate afresh.
        val old = savedPrinter
        if (old != null && old.serial != s.serial) s = s.copy(certFingerprint = null)
        store.save(s)
        if (prefs.demoActive) {
            prefs.demoActive = false
            uniffi.p1s_ffi.stopDemoPrinter()
        }
        connect(s)
    }

    fun reconnect() { _settings.value?.let { connect(it) } }

    fun disconnect() {
        stopCamera()
        endStream()
        watching = false
        _watchVerdict.value = null
        _watchAlert.value = null
        _homed.value = false
        forgetToolhead()
        _commandStates.value = emptyMap()
        val s = session
        session = null
        if (s != null) scope.launch { runCatching { s.closeSession() } }
        _status.value = null
        _statusIsCached.value = false
        _connection.value = ConnectionState.Closed
    }

    /** Forget the printer's certificate so the next connection trusts it again. */
    fun forgetCertificate() {
        val s = _settings.value ?: return
        val fresh = s.copy(certFingerprint = null)
        if (!isDemo) store.save(fresh)
        connect(fresh)
    }

    /** Every printer saved on this phone. */
    fun savedPrinters(): List<PrinterSettings> = store.savedPrinters()

    /** Forget a printer that isn't in use, with its access code. */
    fun forgetPrinter(serial: String) = store.forget(serial)

    /** Switch to another saved printer, as on the iPad. */
    fun switchPrinter(to: PrinterSettings) {
        store.save(to)
        if (prefs.demoActive) {
            prefs.demoActive = false
            uniffi.p1s_ffi.stopDemoPrinter()
        }
        connect(to)
    }

    fun removePrinter() {
        disconnect()
        store.clear()
        _settings.value = null
    }

    @Volatile var lastStatusAt = 0L
        private set

    /** Seconds since the printer last reported, while connected. */
    fun secondsSinceUpdate(): Long? = if (lastStatusAt == 0L || _connection.value !is ConnectionState.Connected) null
        else (System.currentTimeMillis() - lastStatusAt) / 1000

    /** The app came back to the front or the network changed. */
    fun wake() {
        val s = session ?: return
        scope.launch { runCatching { s.wake() } }
    }

    // Demo printer

    /**
     * Starts the demo printer in the model's own scope: the setup screen that
     * asks for it goes away as soon as the demo starts, and its scope with it.
     */
    fun useDemoPrinter() {
        if (_startingDemo.value) return
        prefs.demoActive = true
        _startingDemo.value = true
        scope.launch { startDemo() }
    }

    fun leaveDemoPrinter() {
        prefs.demoActive = false
        _startingDemo.value = false
        disconnect()
        uniffi.p1s_ffi.stopDemoPrinter()
        _settings.value = store.load()
        _settings.value?.let { connect(it) }
    }

    private suspend fun startDemo() {
        try {
            val s = withContext(Dispatchers.IO) { uniffi.p1s_ffi.startDemoPrinter(demoPace()) }
            _startingDemo.value = false
            connect(s)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _startingDemo.value = false
            prefs.demoActive = false
            _settings.value = store.load()
            _settings.value?.let { connect(it) }
            show(e)
        }
    }

    /** For the emulator tests: start on the demo printer without going through setup. */
    fun startDemoFromTest() = useDemoPrinter()

    /**
     * For the emulator tests: starts one of the demo printer's sample prints
     * from its SD card. Does nothing unless the demo printer is in use.
     */
    fun startDemoSampleForTest() {
        val s = session ?: return
        if (!isDemo) return
        scope.launch {
            try {
                val file = s.listFiles().firstOrNull { !it.isDir && it.name.endsWith(".3mf", ignoreCase = true) } ?: return@launch
                val bytes = s.downloadFile(file.name)
                s.printSdFile(bytes, file.name, uniffi.p1s_ffi.defaultPrintRequest(1u))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                show(e)
            }
        }
    }

    /** For the emulator tests: a demo printer condition, such as a stopped hotend fan. */
    /** Settings › Demo printer › Pace. */
    fun demoPace() = if (prefs.string("pref.demo.pace", "quick") == "realTime") DemoPace.REAL_TIME else DemoPace.QUICK

    fun applyDemoPace() { if (isDemo) runCatching { uniffi.p1s_ffi.setDemoPace(demoPace()) } }

    fun setDemoConditionForTest(condition: uniffi.p1s_ffi.DemoCondition, on: Boolean) {
        if (!isDemo) return
        try { uniffi.p1s_ffi.setDemoCondition(condition, on) } catch (e: Exception) { show(e) }
    }

    fun trigger(event: DemoEvent) {
        try { uniffi.p1s_ffi.triggerDemoEvent(event) } catch (e: Exception) { show(e) }
    }

    // Commands

    /** Runs a printer command with a spinner, and a message when it's done or fails. */
    /** Set once a Home goes through this session, so moves are allowed. */
    private val _homed = MutableStateFlow(false)
    val homed: StateFlow<Boolean> = _homed

    /** Where a control's last command stands, by a key such as "nozzle", as on the iPad. */
    sealed class CommandState {
        object Sending : CommandState()
        data class Confirmed(val at: Long) : CommandState()
        /** Sent, but the printer hasn't acknowledged it yet. */
        data class Unverified(val at: Long) : CommandState()
        data class Refused(val reason: String) : CommandState()
    }

    private val _commandStates = MutableStateFlow<Map<String, CommandState>>(emptyMap())
    val commandStates: StateFlow<Map<String, CommandState>> = _commandStates
    private fun setState(key: String, st: CommandState) { _commandStates.value = _commandStates.value + (key to st) }

    /** The app's own count of where the toolhead is; the P1S doesn't report it. */
    data class Toolhead(val x: Double? = null, val y: Double? = null, val z: Double? = null) {
        val known get() = x != null || y != null || z != null
    }
    private val _toolhead = MutableStateFlow(Toolhead())
    val toolhead: StateFlow<Toolhead> = _toolhead

    /** After moves the app can't follow exactly. */
    fun forgetToolhead() { _toolhead.value = Toolhead() }

    /** Note a move the printer accepted. */
    fun noteMove(dx: Double? = null, dy: Double? = null, dz: Double? = null, x: Double? = null, y: Double? = null, z: Double? = null) {
        val t = uniffi.p1s_ffi.printerTravel()
        fun clamp(v: Double, hi: Float) = v.coerceIn(0.0, hi.toDouble())
        var h = _toolhead.value
        h = h.copy(
            x = x?.let { clamp(it, t.xMax) } ?: h.x?.let { clamp(it + (dx ?: 0.0), t.xMax) },
            y = y?.let { clamp(it, t.yMax) } ?: h.y?.let { clamp(it + (dy ?: 0.0), t.yMax) },
            z = z?.let { clamp(it, t.zMax) } ?: h.z?.let { clamp(it + (dz ?: 0.0), t.zMax) },
        )
        _toolhead.value = h
    }

    /**
     * Run a printer command with a banner on failure. With a [key], the
     * control's own status line shows where it stands, and a second press
     * while the first is still sending is ignored.
     */
    fun perform(
        label: String,
        success: String? = null,
        key: String? = null,
        then: (() -> Unit)? = null,
        op: suspend (PrinterSession) -> CommandResult,
    ) {
        val s = session
        if (s == null) {
            show("Not connected to the printer", true)
            key?.let { setState(it, CommandState.Refused("Not connected")) }
            return
        }
        Diagnostics.note("Command: $label")
        if (key != null) {
            if (_commandStates.value[key] == CommandState.Sending) return
            setState(key, CommandState.Sending)
        } else {
            // Keyed commands show their own state; only the others use the shared spinner.
            _pending.value = label
        }
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) { op(s) }
                then?.invoke()
                when (result) {
                    CommandResult.CONFIRMED -> {
                        key?.let { setState(it, CommandState.Confirmed(System.currentTimeMillis())) }
                        if (key == "home") { _homed.value = true; forgetToolhead() }
                        if (key == null) success?.let { show(it, false) }
                    }
                    CommandResult.SENT -> {
                        key?.let { setState(it, CommandState.Unverified(System.currentTimeMillis())) }
                        // The printer often answers a home late; moves are allowed.
                        if (key == "home") _homed.value = true
                        if (key == null) show("$label: sent, waiting for the printer to report it", false)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                key?.let { setState(it, CommandState.Refused(describe(e))) }
                show(e)
            } finally {
                if (key == null) _pending.value = null
            }
        }
    }

    fun home() = perform("Home all axes", key = "home") { it.home() }

    private val _emergencyRunning = MutableStateFlow(false)
    val emergencyRunning: StateFlow<Boolean> = _emergencyRunning

    /**
     * Turns both heaters off, runs every fan at full to cool the printer and
     * turns the light on. A running print is stopped for good. Power stays on.
     * Each step is tried even if one before it fails; the message says which went through.
     */
    fun emergencyStop() {
        val s = session
        if (s == null) {
            show("Not connected to the printer, so nothing was sent. Switch the printer off at its power switch.", true)
            return
        }
        if (_emergencyRunning.value) return
        _emergencyRunning.value = true
        scope.launch {
            val steps: List<Pair<String, suspend () -> CommandResult>> = buildList {
                if (_status.value?.jobActive == true) add("Stop the print" to { s.stop() })
                add("Nozzle heater off" to { s.setNozzleTemp(0u) })
                add("Bed heater off" to { s.setBedTemp(0u) })
                add("Part fan to full" to { s.setFan(uniffi.p1s_ffi.FanKind.PART, 100u) })
                add("Side fan to full" to { s.setFan(uniffi.p1s_ffi.FanKind.AUX, 100u) })
                add("Exhaust fan to full" to { s.setFan(uniffi.p1s_ffi.FanKind.CHAMBER, 100u) })
                add("Chamber light on, for the camera" to { s.setLight(true) })
            }
            val failed = mutableListOf<String>()
            for ((name, op) in steps) {
                try { op() } catch (e: CancellationException) { throw e } catch (e: Exception) { failed += name }
            }
            _emergencyRunning.value = false
            if (failed.isEmpty()) show("Emergency stop sent: heaters off, fans at full, light on.", false)
            else show("Emergency stop: these didn't go through: ${failed.joinToString(", ")}. If the printer is still heating, switch it off at its power switch.", true)
        }
    }

    // Files and printing

    private fun need(): PrinterSession = session ?: throw P1sException.NotConnected("Not connected to the printer")

    /** Reads a sliced file's plates and filaments, away from the main thread. */
    suspend fun preview(bytes: ByteArray, plate: UInt?): uniffi.p1s_ffi.PrintPreview = withContext(Dispatchers.Default) {
        val s = session
        if (s != null) s.previewPrint(bytes, plate) else uniffi.p1s_ffi.previewFile(bytes, plate)
    }

    /** Uploads a file to the printer's SD card and starts it. [progress] gets 0 to 1. */
    suspend fun startPrint(
        bytes: ByteArray,
        fileName: String,
        request: uniffi.p1s_ffi.PrintRequest,
        progress: (Float) -> Unit,
    ): CommandResult {
        val s = need()
        var lastTenth = -1
        val bridge = object : uniffi.p1s_ffi.ProgressObserver {
            override fun onProgress(sentBytes: ULong, totalBytes: ULong) {
                val f = if (totalBytes == 0uL) 0f else (sentBytes.toDouble() / totalBytes.toDouble()).toFloat()
                // Every chunk reports; only whole tenths of a percent go to the screen.
                val tenth = (f * 1000).toInt()
                if (tenth == lastTenth) return
                lastTenth = tenth
                scope.launch { progress(f) }
            }
        }
        val result = withContext(Dispatchers.IO) { s.printFile(bytes, fileName, request, bridge) }
        _lastSent.value = SentJob(fileName, bytes, null, request.plate)
        watchForStart()
        return result
    }

    /** The upload under way, 0 to 1, or null. Kept here so it outlives the screen that started it. */
    private val _upload = MutableStateFlow<Float?>(null)
    val upload: StateFlow<Float?> = _upload

    /**
     * Uploads and starts a print in the model's own scope, so folding the
     * phone or leaving the screen doesn't cancel it halfway. [done] gets
     * the result, or the error's text.
     */
    fun printFile(
        bytes: ByteArray,
        fileName: String,
        request: uniffi.p1s_ffi.PrintRequest,
        done: (CommandResult?, String?) -> Unit,
    ) {
        if (_upload.value != null) return
        _upload.value = 0f
        scope.launch {
            try {
                val r = startPrint(bytes, fileName, request) { _upload.value = it }
                _upload.value = null
                show(if (r == CommandResult.CONFIRMED) "Print started" else "Print sent, waiting for the printer", false)
                done(r, null)
            } catch (e: CancellationException) {
                _upload.value = null
                throw e
            } catch (e: Exception) {
                _upload.value = null
                done(null, describe(e))
            }
        }
    }

    /** Prints a file from the SD card again, in the model's own scope. */
    fun reprintSd(name: String, request: (UInt) -> uniffi.p1s_ffi.PrintRequest, done: (Boolean) -> Unit) {
        scope.launch {
            try {
                // Read back to pick the plate and match filaments; not uploaded again.
                val data = downloadFile(name)
                val p = preview(data, null)
                val r = printSdFile(data, name, request(p.plate))
                show(if (r == CommandResult.CONFIRMED) "Print started" else "Print sent, waiting for the printer", false)
                done(true)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                show(e)
                done(false)
            }
        }
    }

    // Rust's async calls are awaited on the IO dispatcher, so their result
    // never comes back inside Rust's own callback on a screen's thread. In the
    // emulator tour, awaiting listFiles from a screen crashed the app in Rust.
    suspend fun listFiles(): List<uniffi.p1s_ffi.SdFile> = withContext(Dispatchers.IO) {
        sdErrorForTest?.takeIf { isDemo }?.let { throw java.io.IOException(it) }
        if (sdEmptyForTest && isDemo) return@withContext emptyList()
        need().listFiles()
    }

    /** For tests on the demo printer, whose card always holds its sample files and timelapse folder. */
    @Volatile var sdEmptyForTest = false

    /** For tests on the demo printer, whose SD card always reads: the error a listing fails with. */
    @Volatile var sdErrorForTest: String? = null
    suspend fun downloadFile(name: String): ByteArray = withContext(Dispatchers.IO) { need().downloadFile(name) }
    suspend fun deleteFile(name: String) = withContext(Dispatchers.IO) { need().deleteFile(name) }

    /** Prints a file that is already on the SD card, without uploading it again. */
    suspend fun printSdFile(bytes: ByteArray, sdName: String, request: uniffi.p1s_ffi.PrintRequest): CommandResult {
        val result = withContext(Dispatchers.IO) { need().printSdFile(bytes, sdName, request) }
        _lastSent.value = SentJob(sdName, bytes, null, request.plate)
        watchForStart()
        return result
    }

    /**
     * A printer that takes the file but never starts it, with no error, is
     * almost always Developer Mode: off, or on but not applied until a restart.
     */
    private fun watchForStart() {
        if (isDemo) return
        scope.launch {
            delay(90_000)
            val st = _status.value ?: return@launch
            if (_connection.value !is ConnectionState.Connected) return@launch
            val idle = st.state == uniffi.p1s_ffi.JobState.IDLE || st.state == uniffi.p1s_ffi.JobState.FINISHED || st.state == uniffi.p1s_ffi.JobState.UNKNOWN
            val explained = st.errorCode != null || st.alerts.any { it.code == "0500_0500_0001_0007" }
            if (idle && !explained) {
                show("The printer took the file but hasn't started printing. If Developer Mode was just turned on, switch the printer off and on again, then start the print from the SD card screen.", true)
            }
        }
    }

    fun refreshNow() { scope.launch { refresh() } }

    suspend fun refresh() { withContext(Dispatchers.IO) { runCatching { session?.refresh() } } }

    // Camera

    /** Which screen started the camera, so a screen closing after another opened it doesn't turn it off. */
    private var cameraOwner: Any? = null
    private var lastFrameAt = 0L
    private val _cameraRunning = MutableStateFlow(false)
    val cameraRunning: StateFlow<Boolean> = _cameraRunning

    /** Shortest time between frames shown, from Settings › Camera (Full, 15 fps, 5 fps). */
    private fun frameIntervalMs(): Long {
        val chosen = when (context.getSharedPreferences("prefs", Context.MODE_PRIVATE).getString("pref.camera.frameRate", "full")) {
            "balanced" -> 1000L / 15
            "saver" -> 1000L / 5
            else -> 0L
        }
        // Battery Saver: 5 frames a second, unless turned off in Settings › Performance.
        val lighter = context.getSharedPreferences("settings", Context.MODE_PRIVATE).getBoolean("pref.performance.batterySaver", true)
        val saving = (context.getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager)?.isPowerSaveMode == true
        return if (lighter && saving) maxOf(chosen, 1000L / 5) else chosen
    }

    /** A screen wants the camera. */
    fun startCamera(owner: Any? = null) {
        cameraOwner = owner
        cameraWanted = true
        cameraOptOutJob = null
        _cameraError.value = null
        ensureStream()
        _cameraRunning.value = streamOn
    }

    /**
     * The screen is done with the camera, or the person pressed Stop. The
     * stream keeps running while detection watches a print and the person
     * didn't stop it themselves. With [owner], only stops when that screen
     * still has the camera.
     */
    fun stopCamera(owner: Any? = null, byPerson: Boolean = false) {
        if (owner != null && owner != cameraOwner) return
        cameraOwner = null
        cameraWanted = false
        _cameraRunning.value = false
        _cameraFrame.value = null
        if (byPerson) status.value?.jobName?.let { cameraOptOutJob = it }
        if (!watchNeedsCamera) endStream()
    }

    @Volatile private var cameraWanted = false
    @Volatile private var streamOn = false
    @Volatile private var watching = false
    @Volatile private var lastWatched = 0L
    private var streamRetryAt = 0L
    /** The person stopped the camera during this print: detection keeps to the printer's reports until the next print. */
    private var cameraOptOutJob: String? = null
    /** The paired PC, which can measure camera frames for failure detection. */
    var pcServer: PcServer? = null

    private fun ensureStream() {
        val s = session ?: return
        if (streamOn) return
        streamOn = true
        s.startCamera(object : CameraObserver {
            override fun onFrame(jpeg: ByteArray) {
                val now = System.currentTimeMillis()
                // About one frame every two seconds goes to the failure detector.
                if (watching && now - lastWatched >= 2000) {
                    lastWatched = now
                    val pc = pcServer
                    if (pc != null) pc.analyse(jpeg, watch) { scope.launch { refreshVerdict() } }
                    else { runCatching { watch.addFrame(jpeg) }; scope.launch { refreshVerdict() } }
                }
                if (!cameraWanted || now - lastFrameAt < frameIntervalMs()) return
                lastFrameAt = now
                _cameraFrame.value = jpeg
            }
            override fun onCameraStopped(message: String) {
                scope.launch {
                    streamOn = false
                    _cameraRunning.value = false
                    _cameraError.value = plainLanguage(message)
                    streamRetryAt = System.currentTimeMillis() + 30_000
                }
            }
        })
    }

    private fun endStream() {
        if (streamOn) session?.stopCamera()
        streamOn = false
        _cameraRunning.value = false
    }

    // Failure detection, as on the iPad: the Rust detector is fed every status
    // report and a camera frame about every two seconds while a print runs.

    val watch = uniffi.p1s_ffi.FailureWatch(watchSensitivity())
    private val _watchVerdict = MutableStateFlow<uniffi.p1s_ffi.WatchVerdict?>(null)
    val watchVerdict: StateFlow<uniffi.p1s_ffi.WatchVerdict?> = _watchVerdict
    /** An alert waiting for the person, shown full screen. */
    private val _watchAlert = MutableStateFlow<uniffi.p1s_ffi.WatchFinding?>(null)
    val watchAlert: StateFlow<uniffi.p1s_ffi.WatchFinding?> = _watchAlert
    private val alertedKinds = mutableSetOf<uniffi.p1s_ffi.WatchFindingKind>()
    private val pausedKinds = mutableSetOf<uniffi.p1s_ffi.WatchFindingKind>()
    private var watchJob: String? = null
    private var watchFahrenheit: Boolean? = null

    fun watchSensitivity() = when (prefs.string("pref.watch.sensitivity", "normal")) {
        "low" -> uniffi.p1s_ffi.WatchSensitivity.LOW
        "high" -> uniffi.p1s_ffi.WatchSensitivity.HIGH
        else -> uniffi.p1s_ffi.WatchSensitivity.NORMAL
    }
    private val watchEnabled get() = prefs.bool("pref.watch.enabled", true)

    /** Detection is on and a print is under way. */
    private val watchActive: Boolean
        get() {
            val s = status.value ?: return false
            if (!watchEnabled || _connection.value !is ConnectionState.Connected || !s.jobActive) return false
            return s.state == JobState.PRINTING || s.state == JobState.PREPARING || s.state == JobState.PAUSED
        }

    /** Detection wants camera frames now. */
    private val watchNeedsCamera: Boolean
        get() {
            val s = status.value ?: return false
            return watchActive && s.state == JobState.PRINTING && (cameraOptOutJob == null || cameraOptOutJob != s.jobName)
        }

    fun setWatchSensitivity() {
        watch.setSensitivity(watchSensitivity())
        refreshVerdict()
    }

    private fun watchStatus(snapshot: StatusSnapshot) {
        val f = prefs.fahrenheit.value
        if (f != watchFahrenheit) { watch.setFahrenheit(f); watchFahrenheit = f }
        if (!snapshot.jobActive) {
            // The job is over. The printer keeps its name afterwards, so printing the same file
            // again is a new job too: what was alerted or paused for this one starts fresh, as
            // the Rust watch itself does.
            if (watchJob != null) { watchJob = null; alertedKinds.clear(); pausedKinds.clear(); cameraOptOutJob = null }
        } else if (snapshot.jobName != watchJob) {
            watchJob = snapshot.jobName
            alertedKinds.clear(); pausedKinds.clear()
            _watchAlert.value = null
            if (cameraOptOutJob != snapshot.jobName) cameraOptOutJob = null
        }
        runCatching { watch.updateStatus(snapshot) }
        val active = watchActive
        watching = active
        if (watchNeedsCamera && !streamOn && System.currentTimeMillis() >= streamRetryAt) ensureStream()
        else if (streamOn && !cameraWanted && !watchNeedsCamera) endStream()
        if (active || _watchVerdict.value != null) refreshVerdict()
    }

    private fun refreshVerdict() {
        if (!watchEnabled || status.value?.jobActive != true) { _watchVerdict.value = null; return }
        val verdict = runCatching { watch.verdict() }.getOrNull() ?: return
        if (verdict != _watchVerdict.value) _watchVerdict.value = verdict
        val worst = verdict.findings.firstOrNull() ?: return
        if (worst.level != uniffi.p1s_ffi.WatchLevel.ALERT || worst.kind in alertedKinds) return
        alertedKinds += worst.kind
        _watchAlert.value = worst
        if (prefs.bool("pref.watch.notify", true)) runCatching { onFailureAlert?.invoke(worst, status.value?.jobName) }
        val pauseAt = when (watchSensitivity()) {
            uniffi.p1s_ffi.WatchSensitivity.LOW -> 0.85f
            uniffi.p1s_ffi.WatchSensitivity.NORMAL -> 0.75f
            uniffi.p1s_ffi.WatchSensitivity.HIGH -> 0.65f
        }
        if (prefs.bool("pref.watch.autoPause", false) && status.value?.state == JobState.PRINTING &&
            worst.confidence >= pauseAt && worst.kind !in pausedKinds) {
            pausedKinds += worst.kind
            perform("Pause", success = "Paused: ${worst.title.lowercase()}") { it.pause() }
        }
    }

    /** The person says this finding is wrong for the print in hand. */
    fun ignoreFinding(kind: uniffi.p1s_ffi.WatchFindingKind) {
        runCatching { watch.dismiss(kind) }
        if (_watchAlert.value?.kind == kind) _watchAlert.value = null
        refreshVerdict()
    }

    fun closeWatchAlert() { _watchAlert.value = null }

    /** Posts the notification; set by the app, which owns the notification code. */
    var onFailureAlert: ((uniffi.p1s_ffi.WatchFinding, String?) -> Unit)? = null

    // Messages

    fun show(text: String, isError: Boolean, undo: java.util.UUID? = null) {
        // Confirmations can be turned off in Settings › Alerts and banners; errors and undo always show.
        if (!isError && undo == null && !prefs.bool("pref.banner.success", true)) return
        _banner.value = Banner(text, isError, undo)
        bannerJob?.cancel()
        bannerJob = scope.launch {
            val base = when (prefs.string("pref.banner.duration", "normal")) { "short" -> 2000L; "long" -> 6000L; else -> 3000L }
            delay(if (isError || undo != null) base * 2 else base)
            _banner.value = null
        }
    }

    fun show(e: Throwable) = show(describe(e), true)
    fun describe(e: Throwable) = com.printdeck.android.model.describe(e)

    /** A print just started from this app; see the finish notification. */
    fun noteStarted() { watchForStart() }

    fun dismissBanner() { _banner.value = null }

    // Saved status, shown at launch until the printer's first report

    private fun cacheFile(): File? {
        val key = if (prefs.demoActive) "demo" else _settings.value?.serial?.takeIf { it.isNotEmpty() } ?: return null
        val safe = key.filter { it.isLetterOrDigit() }.ifEmpty { "printer" }
        return File(context.filesDir, "status-$safe.bin")
    }

    private fun loadCachedStatus() {
        if (_status.value != null) return
        val f = cacheFile() ?: return
        if (!f.exists()) return
        val saved = runCatching { uniffi.p1s_ffi.statusFromCache(f.readBytes()) }.getOrNull() ?: return
        if (!saved.hasData) return
        _status.value = saved
        _statusIsCached.value = true
    }

    fun saveStatusCache(force: Boolean = false) {
        if (_statusIsCached.value) return
        val s = session ?: return
        val f = cacheFile() ?: return
        val now = System.currentTimeMillis()
        if (!force && now - lastCacheSave < 60_000) return
        lastCacheSave = now
        val bytes = s.statusCache()
        if (bytes.isEmpty()) return
        scope.launch(Dispatchers.IO) { runCatching { f.writeBytes(bytes) } }
    }

    private fun watchNetwork() {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return
        runCatching {
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) { scope.launch { wake() } }
            })
        }
    }

    /** For tests on the demo printer: a job error code (and its text) laid on every report. */
    @Volatile var errorForTest: Pair<String, String?>? = null

    /** For tests on the demo printer: reports it can't make, such as a firmware update or an external spool, laid on each one. */
    @Volatile var statusForTest: ((StatusSnapshot) -> StatusSnapshot)? = null

    /** Rust calls these on its own threads; state is set on the main thread. */
    private inner class Bridge : PrinterObserver {
        override fun onStatus(raw: StatusSnapshot) {
            // The demo printer never fails a job with an error code, so a test can lay one on.
            val withError = errorForTest?.takeIf { isDemo }?.let { (c, t) -> raw.copy(errorCode = c, errorText = t) } ?: raw
            val status = statusForTest?.takeIf { isDemo }?.invoke(withError) ?: withError
            scope.launch {
                // The session hands over its empty starting report straight away. That isn't
                // the printer talking, so the saved report stays until a real one comes in.
                if (_statusIsCached.value && !status.hasData) return@launch
                val previous = if (_statusIsCached.value) null else _status.value
                _status.value = status
                _statusIsCached.value = false
                lastStatusAt = System.currentTimeMillis()
                if (previous?.jobActive == true && !status.jobActive) _lastSent.value = null
                // A print homes and moves on its own, so the app's count and "homed" start again.
                if (previous != null && previous.jobActive != status.jobActive) { _homed.value = false; forgetToolhead() }
                onStatusChange?.invoke(previous, status)
                watchStatus(status)
                saveStatusCache()
            }
        }

        override fun onConnection(state: ConnectionState) {
            scope.launch {
                _connection.value = state
                // The printer's certificate is trusted on first connection:
                // keep its fingerprint with the saved details.
                if (state is ConnectionState.Connected && !isDemo) {
                    val fp = withContext(Dispatchers.IO) { runCatching { session?.settings() }.getOrNull() }?.certFingerprint
                    val cur = _settings.value
                    if (fp != null && cur != null && cur.certFingerprint != fp) {
                        val updated = cur.copy(certFingerprint = fp)
                        _settings.value = updated
                        store.save(updated)
                    }
                }
            }
        }
    }
}

/** Plain-language text for errors from Rust. */
fun describe(e: Throwable): String {
    // The patched bindings give each Rust error's text as its message.
    val message = e.message ?: e.toString()
    val plain = plainLanguage(message)
    return plain.replaceFirstChar { it.uppercase() }
}

/** The common network and file errors in plain words, as on the iPad, with Linux's error numbers. */
fun plainLanguage(raw: String): String {
    val lower = raw.lowercase()
    val reach = "Check that it's on and on the same Wi-Fi as this phone, then try again."
    if ("connection refused" in lower || "os error 111" in lower) return "The printer turned down the connection. $reach"
    if ("host is unreachable" in lower || "no route to host" in lower || "network is unreachable" in lower ||
        "os error 113" in lower || "os error 101" in lower
    ) return "Can't reach the printer on the network. $reach"
    if ("ftp server didn't answer" in lower || "timed out" in lower || "os error 110" in lower)
        return "The printer didn't answer in time. Check the IP address matches the one on the printer's WLAN page. $reach"
    if ("ftp server said 550" in lower || "ftp server said 552" in lower || "ftp server said 553" in lower)
        return "The printer couldn't save the file. Its microSD card may be full, locked or missing."
    if ("unexpected ftp reply" in lower || "ftp server said" in lower)
        return "The file transfer to the printer failed. Try again; if it keeps failing, restart the printer."
    if (lower.startsWith("mqtt client error") || lower == "connection closed")
        return "The connection to the printer dropped. The app reconnects by itself."
    var text = raw
    if (text.lowercase().startsWith("camera: ")) text = text.drop("camera: ".length)
    if (text.lowercase().startsWith("network error: ")) text = text.drop("network error: ".length)
    return text
}
