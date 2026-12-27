package com.printdeck.android.model

import android.content.Context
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
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.PrintLibrary
import uniffi.p1s_ffi.PrintNowResult
import uniffi.p1s_ffi.PrintRequest
import uniffi.p1s_ffi.ProgressObserver
import uniffi.p1s_ffi.QueueEntry
import uniffi.p1s_ffi.QueueNext
import uniffi.p1s_ffi.QueueNotice
import uniffi.p1s_ffi.QueueState
import uniffi.p1s_ffi.SavedModel
import java.io.File
import java.util.UUID

enum class LibrarySort(val title: String) {
    ADDED("Recently added"), NAME("Name"), LAST_PRINTED("Recently printed"),
    MOST_PRINTED("Most printed"), PRINT_TIME("Print time"), SIZE("File size");

    fun sorted(m: List<SavedModel>): List<SavedModel> = when (this) {
        ADDED -> m.sortedByDescending { it.addedUnix }
        NAME -> m.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
        LAST_PRINTED -> m.sortedWith(compareByDescending<SavedModel> { it.lastPrintedUnix ?: 0u }.thenByDescending { it.addedUnix })
        MOST_PRINTED -> m.sortedWith(compareByDescending<SavedModel> { it.printCount }.thenByDescending { it.addedUnix })
        PRINT_TIME -> m.sortedBy { it.plates.firstOrNull()?.printMinutes ?: 0u }
        SIZE -> m.sortedByDescending { it.fileSize }
    }
}

/**
 * Saved models, favorites and the print queue, over the Rust PrintLibrary,
 * as on the iPad (LibraryModel.swift). The queue never starts a print by
 * itself: after each print the person confirms the build plate is clear.
 */
class LibraryModel(
    context: Context,
    private val printer: PrinterModel,
    private val alerts: () -> AlertCenter,
    private val settings: Settings,
    val history: UndoHistory,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val dir = File(context.filesDir, "Library").apply { mkdirs() }
    private val prefs = context.getSharedPreferences("prefs", Context.MODE_PRIVATE)
    private var library: PrintLibrary? = null

    private val _models = MutableStateFlow<List<SavedModel>>(emptyList())
    val models: StateFlow<List<SavedModel>> = _models
    private val _queue = MutableStateFlow<List<QueueEntry>>(emptyList())
    val queue: StateFlow<List<QueueEntry>> = _queue
    private val _next = MutableStateFlow<QueueNext>(QueueNext.Empty)
    val next: StateFlow<QueueNext> = _next
    private val _upload = MutableStateFlow<Float?>(null)
    val upload: StateFlow<Float?> = _upload
    private val _loadError = MutableStateFlow<String?>(null)
    val loadError: StateFlow<String?> = _loadError

    var favoritesOnly = false
        set(v) { field = v; reloadModels() }
    /** Words and filter chips in the search field. */
    var query = SmartSearchState()
        set(v) { if (v != field) { field = v; reloadModels() } }
    private val _searchValues = MutableStateFlow<Map<String, List<String>>>(emptyMap())
    /** Values each search filter can take, for the chips. */
    val searchValues: StateFlow<Map<String, List<String>>> = _searchValues
    var sort: LibrarySort = runCatching { LibrarySort.valueOf(prefs.getString("pref.library.sort", null) ?: "") }.getOrDefault(LibrarySort.ADDED)
        set(v) { field = v; prefs.edit().putString("pref.library.sort", v.name).apply(); reloadModels() }

    private class Removal(val ids: List<String>, val job: Job)
    private val removals = mutableMapOf<UUID, Removal>()
    private var hidden = emptySet<String>()

    init {
        try {
            library = PrintLibrary.open(dir.path)
        } catch (e: Exception) {
            // A damaged index is set aside by Rust; opening again starts fresh.
            _loadError.value = printer.describe(e)
            library = runCatching { PrintLibrary.open(dir.path) }.getOrNull()
        }
        reload()
    }

    val printLibrary get() = library

    fun reload() { reloadModels(); reloadQueue() }

    val allModels get() = sort.sorted((library?.models(false, "") ?: emptyList()).filter { it.id !in hidden })

    private fun reloadModels() {
        var all = (library?.models(favoritesOnly, "") ?: emptyList()).filter { it.id !in hidden }
        _searchValues.value = mapOf(
            "type" to all.map { fileType(it.name) }.toSortedSet().toList(),
            "site" to all.mapNotNull { it.sourceSite }.toSortedSet().toList(),
            "date" to listOf("today", "this week", "this month", "this year"),
        )
        if (!query.isEmpty) {
            // Typo-tolerant words and the type, site and date filters; the
            // order comes from the sort the person picked, not the score.
            val items = all.map { m ->
                uniffi.p1s_ffi.SearchItem(m.id, m.name, listOf(m.sourceSite ?: ""), "Library",
                    listOf(uniffi.p1s_ffi.SearchFilter("type", fileType(m.name).lowercase()), uniffi.p1s_ffi.SearchFilter("site", (m.sourceSite ?: "").lowercase())),
                    m.addedUnix.toLong())
            }
            val hits = uniffi.p1s_ffi.searchItems(query.query(SEARCH_KEYS), items, System.currentTimeMillis() / 1000).map { it.id }.toSet()
            all = all.filter { it.id in hits }
        }
        all = sort.sorted(all)
        if (settings.bool(SettingKey.favoritesFirst)) all = all.filter { it.favorite } + all.filter { !it.favorite }
        _models.value = all
    }

    val mixedFileTypes get() = _models.value.map { fileType(it.name) }.toSet().size > 1

    fun reloadQueue() {
        val lib = library ?: return
        val q = lib.queue().filter { it.modelId !in hidden }
        if (q != _queue.value) _queue.value = q
        val s = printer.currentSession
        val n = if (s != null) lib.next(s) else if (q.any { it.state is QueueState.Waiting }) QueueNext.PrinterUnknown else QueueNext.Empty
        if (n != _next.value) _next.value = n
    }

    // Models

    fun add(bytes: ByteArray, name: String, site: String? = null, url: String? = null): SavedModel? {
        val lib = library ?: return null
        return try {
            val m = lib.addModel(bytes, name, site, url)
            reloadModels()
            // Prepare the 3D shape now, so the first open is as quick as a second.
            val plate = m.plates.firstOrNull()?.index ?: 1u
            scope.launch(Dispatchers.IO) { runCatching { lib.shape(m.id, plate) } }
            printer.show("Saved ${m.name} to your library", false)
            m
        } catch (e: CancellationException) { throw e } catch (e: Exception) { printer.show(e); null }
    }

    /** The demo printer's sample prints, once, marked "Demo printer". */
    fun addDemoSamples() {
        val lib = library ?: return
        val have = allModels.map { it.name }.toSet()
        var added = false
        for (s in uniffi.p1s_ffi.demoSamplePrints()) {
            if (s.title in have) continue
            if (runCatching { lib.addModel(s.data, s.title, "Demo printer", null) }.isSuccess) added = true
        }
        if (added) reloadModels()
    }

    fun toggleFavorite(m: SavedModel) {
        val id = m.id; val now = !m.favorite
        if (!run { it.setFavorite(id, now) }) return
        history.record(if (now) "Add to favorites" else "Remove from favorites",
            undo = { run { it.setFavorite(id, !now) } }, redo = { run { it.setFavorite(id, now) } })
    }

    fun setFavorite(list: List<SavedModel>, favorite: Boolean) {
        val changed = list.filter { it.favorite != favorite }.map { it.id }
        if (changed.isEmpty()) return
        val apply = { v: Boolean -> run { lib -> changed.forEach { lib.setFavorite(it, v) } }; Unit }
        apply(favorite)
        history.record(if (favorite) "Add to favorites" else "Remove from favorites", undo = { apply(!favorite) }, redo = { apply(favorite) })
    }

    fun rename(m: SavedModel, name: String) {
        val id = m.id; val old = m.name; val new = name.trim()
        if (new.isEmpty() || new == old || !run { it.renameModel(id, new) }) return
        history.record("Rename", undo = { run { it.renameModel(id, old) } }, redo = { run { it.renameModel(id, new) } })
        printer.show("Renamed to $new", false, undo = history.lastStepId)
    }

    /** Out of sight at once, deleted after [REMOVAL_GRACE_MS] unless undone. */
    fun remove(list: List<SavedModel>) {
        val printing = _queue.value.filter { it.state is QueueState.Printing }.map { it.modelId }.toSet()
        val busy = list.filter { it.id in printing }
        if (busy.isNotEmpty()) {
            printer.show(if (busy.size == 1) "${busy[0].name} is printing right now, so it stays in the library"
                else "${busy.size} of these are printing right now, so they stay in the library", true)
        }
        val keep = list.filter { it.id !in printing }
        val ids = keep.map { it.id }
        if (ids.isEmpty()) return
        val queued = _queue.value.count { it.modelId in ids }
        val token = UUID.randomUUID()
        hide(ids, token)
        history.record(if (keep.size == 1) "Remove ${keep[0].name}" else "Remove ${keep.size} models", token,
            undo = { unhide(token) }, redo = { hide(ids, token) })
        var text = if (keep.size == 1) "Removed ${keep[0].name}" else "Removed ${keep.size} models"
        if (queued > 0) text += if (queued == 1) " and 1 queued print" else " and $queued queued prints"
        printer.show(text, false, undo = history.lastStepId)
    }

    private fun hide(ids: List<String>, token: UUID) {
        removals[token]?.job?.cancel()
        val job = scope.launch { delay(REMOVAL_GRACE_MS); commitRemoval(token) }
        removals[token] = Removal(ids, job)
        hidden = hidden + ids
        reload()
    }

    private fun unhide(token: UUID) {
        val r = removals.remove(token) ?: return
        r.job.cancel()
        hidden = removals.values.flatMap { it.ids }.toSet()
        reload()
    }

    private fun commitRemoval(token: UUID) {
        val r = removals.remove(token) ?: return
        r.job.cancel()
        history.forget(token)
        hidden = removals.values.flatMap { it.ids }.toSet()
        r.ids.forEach { id -> run { it.removeModel(id) } }
    }

    /** Deletes every removal still waiting: before the queue starts a print, and when the app goes away. */
    fun commitPendingRemovals() { removals.keys.toList().forEach { commitRemoval(it) } }

    fun enqueue(list: List<SavedModel>) {
        val lib = library ?: return
        if (list.isEmpty()) return
        var added = listOf<String>()
        val picks = list.map { it.id to (it.plates.firstOrNull()?.index ?: 1u) }
        val add = {
            added = picks.mapNotNull { (id, plate) ->
                runCatching { lib.enqueue(id, PrintDefaults.request(settings, plate), 1u).id }.onFailure { printer.show(it) }.getOrNull()
            }
            reload()
        }
        add()
        if (added.isEmpty()) return
        history.record(if (list.size == 1) "Add to queue" else "Add ${list.size} to queue",
            undo = { run { l -> added.forEach { l.removeItem(it) } } }, redo = { add() })
        printer.show(when {
            added.size == 1 && list.size == 1 -> "Added ${list[0].name} to the queue"
            added.size == 1 -> "Added 1 model to the queue"
            else -> "Added ${added.size} models to the queue"
        }, false, undo = history.lastStepId)
    }

    fun enqueue(m: SavedModel, request: PrintRequest, copies: UInt) {
        var itemId: String? = null
        val add = { run { itemId = it.enqueue(m.id, request, copies).id } }
        if (!add()) return
        history.record("Add to queue", undo = { itemId?.let { id -> run { it.removeItem(id) } } }, redo = { add() })
        printer.show(if (copies == 1u) "Added ${m.name} to the queue" else "Added $copies × ${m.name} to the queue", false, undo = history.lastStepId)
    }

    /** The saved model a printer job name most likely came from. */
    fun model(matchingJob: String): SavedModel? {
        val target = stem(matchingJob)
        if (target.isEmpty()) return null
        return library?.models(false, target)?.firstOrNull { stem(it.name) == target }
    }

    suspend fun data(m: SavedModel): ByteArray? = withContext(Dispatchers.IO) { runCatching { library?.modelBytes(m.id) }.getOrNull() }
    suspend fun thumbnail(m: SavedModel): ByteArray? =
        if (!m.hasThumbnail) null else withContext(Dispatchers.IO) { library?.thumbnail(m.id) }

    // Queue

    fun remove(e: QueueEntry) {
        val id = e.id
        if (e.state is QueueState.Printing || !run { it.removeItem(id) }) return
        history.record("Remove from queue", undo = { run { it.restoreItems(listOf(id)) } }, redo = { run { it.removeItem(id) } })
        printer.show("Removed ${e.modelName.ifEmpty { "the print" }} from the queue", false, undo = history.lastStepId)
    }

    fun retry(e: QueueEntry) { run { it.retryItem(e.id) } }

    fun clearFinished() {
        var ids = listOf<String>()
        if (!run { ids = it.clearFinished() } || ids.isEmpty()) return
        history.record("Clear finished", undo = { run { it.restoreItems(ids) } },
            redo = { run { l -> ids.forEach { id -> runCatching { l.removeItem(id) } } } })
        printer.show(if (ids.size == 1) "Cleared 1 finished print" else "Cleared ${ids.size} finished prints", false, undo = history.lastStepId)
    }

    /** Moves the visible row [from] to sit at visible position [to]. */
    fun move(from: Int, to: Int) {
        val lib = library ?: return
        val visible = _queue.value.map { it.id }.toMutableList()
        if (from !in visible.indices || to !in visible.indices || from == to) return
        val id = visible.removeAt(from); visible.add(to, id)
        val full = lib.queue().map { it.id }
        val oldIndex = full.indexOf(id)
        val at = visible.indexOf(id)
        val rest = full.filter { it != id }
        val newIndex = when {
            at + 1 < visible.size && rest.indexOf(visible[at + 1]) >= 0 -> rest.indexOf(visible[at + 1])
            at > 0 && rest.indexOf(visible[at - 1]) >= 0 -> rest.indexOf(visible[at - 1]) + 1
            else -> rest.size
        }
        if (newIndex == oldIndex || !run { it.moveItem(id, newIndex.toUInt()) }) return
        history.record("Move in queue", undo = { run { it.moveItem(id, oldIndex.toUInt()) } }, redo = { run { it.moveItem(id, newIndex.toUInt()) } })
    }

    /** Print a saved model now, through the warning gate; null when it couldn't be queued. */
    suspend fun printNow(m: SavedModel, request: PrintRequest): PrintNowResult? {
        commitPendingRemovals()
        val lib = library ?: return null
        if (!alerts().clearToPrint()) return null
        val s = printer.currentSession ?: kotlin.run {
            printer.show("Not connected to the printer. ${m.name} is saved in your library.", true); return null
        }
        _upload.value = 0f
        return try {
            val r = withContext(Dispatchers.IO) { lib.printNow(m.id, request, s, progress()) }
            if (r is PrintNowResult.Started) {
                printer.noteSent(com.printdeck.android.model.SentJob(m.name, null, m.id, request.plate))
                printer.noteStarted()
            }
            r
        } catch (e: CancellationException) { throw e } catch (e: Exception) { printer.show(e); null } finally {
            _upload.value = null; reload()
        }
    }

    /** The person says the build plate is clear: start the next print. */
    fun plateIsClearStartNext() {
        run { it.confirmPlateClear() }
        startNext()
    }

    fun startNext() {
        scope.launch {
            commitPendingRemovals()
            if (!alerts().clearToPrint()) return@launch
            val lib = library
            val s = printer.currentSession
            if (lib == null || s == null) { printer.show("Not connected to the printer", true); return@launch }
            _upload.value = 0f
            try {
                val r = withContext(Dispatchers.IO) { lib.startNext(s, progress()) }
                printer.noteStarted()
                printer.show(if (r == CommandResult.CONFIRMED) "Next print started" else "Next print sent, waiting for the printer", false)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { printer.show(e) } finally {
                _upload.value = null; reloadQueue()
            }
        }
    }

    /** Called on each new printer report. */
    fun statusChanged() {
        val lib = library ?: return
        val s = printer.currentSession ?: return
        try {
            val notices = lib.observe(s)
            if (notices.isNotEmpty()) reloadModels()
            for (n in notices) when (n) {
                is QueueNotice.Finished -> printer.show(
                    if (n.copiesLeft > 0u) "${n.modelName} finished. Clear the plate to start the next copy." else "${n.modelName} finished", false)
                is QueueNotice.Failed -> printer.show("${n.modelName} failed: ${n.reason}", true)
                is QueueNotice.Started -> Unit
            }
        } catch (e: Exception) { printer.show(e) }
        reloadQueue()
    }

    private fun progress() = object : ProgressObserver {
        var last = -1L
        override fun onProgress(sentBytes: ULong, totalBytes: ULong) {
            val step = if (totalBytes == 0uL) 0L else (sentBytes * 1000uL / totalBytes).toLong()
            if (step != last || sentBytes == totalBytes) {
                last = step
                val f = if (totalBytes == 0uL) 0f else sentBytes.toFloat() / totalBytes.toFloat()
                scope.launch { if (_upload.value != null) _upload.value = f }
            }
        }
    }

    private fun run(op: (PrintLibrary) -> Unit): Boolean {
        val lib = library ?: return false
        return try { op(lib); true } catch (e: CancellationException) { throw e } catch (e: Exception) { printer.show(e); false } finally { reload() }
    }

    companion object {
        const val REMOVAL_GRACE_MS = 10_000L
        val SEARCH_KEYS = listOf("type", "site", "date")

        fun fileType(name: String): String {
            val l = name.lowercase()
            if (l.endsWith(".gcode.3mf")) return "3MF"
            val ext = l.substringAfterLast('.', "")
            return if (ext.isEmpty() || ext == l) "3MF" else ext.uppercase()
        }

        fun stem(name: String): String {
            var s = name.lowercase()
            var changed = true
            while (changed) {
                changed = false
                for (ext in listOf(".3mf", ".gcode", ".stl")) if (s.endsWith(ext)) { s = s.dropLast(ext.length); changed = true }
            }
            return s.trim()
        }
    }
}

/** The print options a new print starts with: Settings › Print defaults, as on the iPad. */
object PrintDefaults {
    const val useAms = "pref.print.useAMS"
    const val timelapse = "pref.print.timelapse"
    const val bedLeveling = "pref.print.bedLeveling"
    const val flowCalibration = "pref.print.flowCalibration"
    const val vibration = "pref.print.vibration"

    fun request(settings: Settings, plate: UInt): PrintRequest {
        val d = uniffi.p1s_ffi.defaultPrintRequest(plate)
        return d.copy(
            useAms = settings.boolOr(useAms, d.useAms),
            timelapse = settings.boolOr(timelapse, d.timelapse),
            bedLeveling = settings.boolOr(bedLeveling, d.bedLeveling),
            flowCalibration = settings.boolOr(flowCalibration, d.flowCalibration),
            vibrationCalibration = settings.boolOr(vibration, d.vibrationCalibration),
            // First-layer inspection needs the X1's lidar; a P1S has none.
            layerInspect = false,
        )
    }
}
