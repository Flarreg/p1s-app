package com.printdeck.android.model

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.Explore
import uniffi.p1s_ffi.ExploreSettings
import uniffi.p1s_ffi.ExploreSource
import uniffi.p1s_ffi.P1sException
import uniffi.p1s_ffi.PrepareObserver
import uniffi.p1s_ffi.PrepareStage
import uniffi.p1s_ffi.PrintNowResult
import uniffi.p1s_ffi.PurgeRequest
import uniffi.p1s_ffi.ReadyToPrint
import uniffi.p1s_ffi.RemoteModel
import uniffi.p1s_ffi.SavedModel
import uniffi.p1s_ffi.SlicerStatus
import uniffi.p1s_ffi.SourceKind

/**
 * The Explore tab, as on the iPad (ExploreModel.swift): Thingiverse through
 * its API with the person's own token; other sites in the app's browser,
 * where the site's own Download button hands the file to the app. Files that
 * aren't sliced yet go to the slice server on the person's computer.
 */
class ExploreModel(
    context: Context,
    private val printer: PrinterModel,
    private val library: LibraryModel,
    private val settings: Settings,
    private val prefs: Prefs,
    pinned: (String, Int) -> String?,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val store = ExploreSettingsStore(context)
    val sources: List<ExploreSource> = uniffi.p1s_ffi.exploreSources()
    val apiSources get() = sources.filter { it.kind == SourceKind.API }
    val browserSources get() = sources.filter { it.kind == SourceKind.BROWSER }

    private val _settings = MutableStateFlow(store.load())
    val exploreSettings: StateFlow<ExploreSettings> = _settings
    private val explore = Explore(HttpBridge(context.cacheDir, pinned), _settings.value)

    var query = ""
    private val _results = MutableStateFlow<List<RemoteModel>>(emptyList())
    val results: StateFlow<List<RemoteModel>> = _results
    private val _searching = MutableStateFlow(false)
    val searching: StateFlow<Boolean> = _searching
    private val _canLoadMore = MutableStateFlow(false)
    val canLoadMore: StateFlow<Boolean> = _canLoadMore
    private val _searchError = MutableStateFlow<String?>(null)
    val searchError: StateFlow<String?> = _searchError
    private val _needsKey = MutableStateFlow(_settings.value.thingiverseToken.isNullOrEmpty())
    val needsKey: StateFlow<Boolean> = _needsKey
    private val _lastQuery = MutableStateFlow("")
    val lastQuery: StateFlow<String> = _lastQuery

    /** A file needs slicing and no slice server is set up: why. */
    val needsSlicer = MutableStateFlow<String?>(null)
    private val _stages = MutableStateFlow<Map<String, PrepareStage>>(emptyMap())
    val stages: StateFlow<Map<String, PrepareStage>> = _stages
    private val _importStage = MutableStateFlow<PrepareStage?>(null)
    val importStage: StateFlow<PrepareStage?> = _importStage
    private val _justSent = MutableStateFlow<Set<String>>(emptySet())
    val justSent: StateFlow<Set<String>> = _justSent

    class PendingWarning(val model: SavedModel, val text: String)
    val pendingWarning = MutableStateFlow<PendingWarning?>(null)
    val pendingClearPlate = MutableStateFlow<SavedModel?>(null)
    class Review(val ready: ReadyToPrint) { val id = System.nanoTime() }
    val pendingReview = MutableStateFlow<Review?>(null)

    private var page = 1u
    private var generation = 0
    private val importLock = Mutex()

    fun save(new: ExploreSettings) {
        store.save(new)
        _settings.value = new
        explore.setSettings(new)
        _needsKey.value = new.thingiverseToken.isNullOrEmpty()
        if (!_needsKey.value && _results.value.isEmpty()) scope.launch { search() }
    }

    private fun applyPurge() {
        if (!settings.bool(SettingKey.purgeEnabled)) { explore.setPurge(null); return }
        explore.setPurge(PurgeRequest(settings.string(SettingKey.purgeLean).toDoubleOrNull() ?: 0.5,
            settings.bool(SettingKey.purgeIntoInfill), settings.bool(SettingKey.purgeIntoSupport)))
    }

    suspend fun slicerStatus(): SlicerStatus = withContext(Dispatchers.IO) { explore.slicerStatus() }

    /** Searches Thingiverse; an empty search shows what's popular. */
    suspend fun search() {
        page = 1u
        _lastQuery.value = query.trim()
        _results.value = emptyList()
        _canLoadMore.value = false
        generation++
        load()
    }

    suspend fun loadMore() {
        if (!_canLoadMore.value || _searching.value) return
        page++
        load()
    }

    private suspend fun load() {
        if (_needsKey.value) return
        val gen = generation
        _searching.value = true
        _searchError.value = null
        try {
            val found = withContext(Dispatchers.IO) { explore.search("thingiverse", _lastQuery.value, page) }
            if (gen != generation) return
            val known = _results.value.map { it.id }.toSet()
            _results.value = _results.value + found.filter { it.id !in known }
            _canLoadMore.value = found.isNotEmpty()
        } catch (e: CancellationException) { throw e } catch (e: P1sException.NeedsKey) {
            _needsKey.value = true
        } catch (e: Exception) {
            if (gen == generation) { _searchError.value = printer.describe(e); _canLoadMore.value = false }
        } finally {
            if (gen == generation) _searching.value = false
        }
    }

    fun browseUrl(source: ExploreSource): String = uniffi.p1s_ffi.exploreBrowseUrl(source.id, query) ?: source.homeUrl

    /** Download the best file, slice it if needed, save it to the library and print it. */
    fun print(m: RemoteModel) {
        if (_stages.value.containsKey(m.id)) return
        val lib = library.printLibrary ?: run {
            printer.show("The library couldn't open, so ${m.name} has nowhere to be saved", true); return
        }
        _stages.value = _stages.value + (m.id to PrepareStage.DOWNLOADING)
        scope.launch {
            try {
                val files = withContext(Dispatchers.IO) { explore.files(m) }
                val file = files.firstOrNull { it.recommended }
                if (file == null) { printer.show("${m.name} has no file this app can print", true); return@launch }
                applyPurge()
                val ready = withContext(Dispatchers.IO) {
                    explore.getPrintable(m, file, lib, observer { st -> if (_stages.value.containsKey(m.id)) _stages.value = _stages.value + (m.id to st) })
                }
                _stages.value = _stages.value - m.id
                markSent(m.id)
                finish(ready)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { show(e) } finally {
                _stages.value = _stages.value - m.id
            }
        }
    }

    /**
     * A file caught in the browser, or opened or shared from elsewhere: same
     * steps as [print]. With [print] false it's only saved to the library.
     * One at a time; a second waits its turn.
     */
    fun importAndPrint(bytes: ByteArray, fileName: String, pageUrl: String?, print: Boolean = true) {
        val lib = library.printLibrary ?: run {
            printer.show("The library couldn't open, so $fileName wasn't saved", true); return
        }
        scope.launch {
            importLock.withLock {
                _importStage.value = PrepareStage.UNPACKING
                try {
                    applyPurge()
                    val ready = withContext(Dispatchers.IO) {
                        explore.importDownload(bytes, fileName, pageUrl, lib, observer { _importStage.value = it })
                    }
                    if (print) finish(ready) else {
                        library.reload()
                        printer.show("Saved ${ready.model.name} to your library${conversionNote(ready)}", false)
                    }
                } catch (e: CancellationException) { throw e } catch (e: Exception) { show(e, alert = print) } finally {
                    _importStage.value = null
                }
            }
        }
    }

    private fun observer(f: (PrepareStage) -> Unit) = object : PrepareObserver {
        override fun onStage(stage: PrepareStage) { scope.launch { f(stage) } }
    }

    private fun markSent(id: String) {
        _justSent.value = _justSent.value + id
        scope.launch { delay(4000); _justSent.value = _justSent.value - id }
    }

    private suspend fun finish(ready: ReadyToPrint) {
        library.reload()
        if (prefs.previewBeforePrint) { pendingReview.value = Review(ready); return }
        if (ready.warnings.isNotEmpty()) {
            val lines = ready.warnings.toMutableList()
            ready.convertedFrom?.let { lines.add(0, "Converted from $it to STL.") }
            pendingWarning.value = PendingWarning(ready.model, lines.joinToString("\n"))
            return
        }
        send(ready.model, note = conversionNote(ready))
    }

    /** Sends a saved model to the printer, or puts it first in the queue. */
    suspend fun send(m: SavedModel, plate: UInt? = null, note: String = "") {
        val request = PrintDefaults.request(settings, plate ?: m.plates.firstOrNull()?.index ?: 1u)
        when (val r = library.printNow(m, request) ?: return) {
            is PrintNowResult.Started -> printer.show(
                (if (r.result == CommandResult.CONFIRMED) "Printing ${m.name}" else "Sent ${m.name}, waiting for the printer") + note, false)
            is PrintNowResult.NeedsClearPlate -> pendingClearPlate.value = m
            is PrintNowResult.Queued -> {
                val place = if (r.ahead == 0u) "first" else "number ${r.ahead + 1u}"
                printer.show("${m.name} is $place in the queue. ${r.reason}", false)
            }
        }
    }

    fun sendLater(m: SavedModel, plate: UInt? = null) { scope.launch { send(m, plate) } }

    fun keepForLater(review: Review) {
        if (pendingReview.value?.id == review.id) pendingReview.value = null
        printer.show("${review.ready.model.name} is saved in your library", false)
    }

    fun plateIsClear() { pendingClearPlate.value = null; library.plateIsClearStartNext() }

    fun notYet() {
        pendingClearPlate.value?.let { printer.show("${it.name} is first in the queue for when the plate is clear", false) }
        pendingClearPlate.value = null
    }

    private fun show(e: Exception, alert: Boolean = true) {
        when (e) {
            is P1sException.NeedsKey -> _needsKey.value = true
            is P1sException.NeedsSlicer -> if (alert) { needsSlicer.value = e.message; return }
            else -> Unit
        }
        printer.show(e)
    }

    companion object {
        fun conversionNote(r: ReadyToPrint): String {
            val from = r.convertedFrom ?: return ""
            val detail = r.notes.firstOrNull()?.let { ". $it" } ?: ""
            return " (converted from $from)$detail"
        }

        fun label(s: PrepareStage) = when (s) {
            PrepareStage.DOWNLOADING -> "Downloading"
            PrepareStage.UNPACKING -> "Unpacking"
            PrepareStage.CONVERTING -> "Converting to STL"
            PrepareStage.SLICING -> "Slicing on your computer"
            PrepareStage.CHECKING -> "Checking"
            PrepareStage.SAVING -> "Saving"
        }
    }
}

/** Tokens are kept encrypted with the phone's keystore; the slicer address in plain prefs. */
class ExploreSettingsStore(context: Context) {
    private val p = context.getSharedPreferences("explore", Context.MODE_PRIVATE)
    private val crypt = SecretBox("printdeck.explore")

    fun load() = ExploreSettings(
        thingiverseToken = p.getString("thingiverse", null)?.let { crypt.open(it) },
        slicerUrl = p.getString("slicerURL", null),
        slicerToken = p.getString("slicer", null)?.let { crypt.open(it) },
    )

    fun save(s: ExploreSettings) {
        p.edit()
            .putString("thingiverse", s.thingiverseToken?.takeIf { it.isNotEmpty() }?.let { crypt.seal(it) })
            .putString("slicerURL", s.slicerUrl)
            .putString("slicer", s.slicerToken?.takeIf { it.isNotEmpty() }?.let { crypt.seal(it) })
            .apply()
    }
}
