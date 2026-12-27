package com.printdeck.android

import android.app.Application
import com.printdeck.android.model.AlertCenter
import com.printdeck.android.model.Incoming
import com.printdeck.android.model.LibraryModel
import com.printdeck.android.model.MaintenanceStore
import com.printdeck.android.model.PrintHistory
import com.printdeck.android.model.PrintNotifier
import com.printdeck.android.model.Prefs
import com.printdeck.android.model.PrinterModel
import com.printdeck.android.model.Settings
import com.printdeck.android.model.SettingsStore
import com.printdeck.android.model.SpoolStore
import com.printdeck.android.model.UndoHistory

/** Owns the app's long-lived objects. One printer connection for the whole app. */
class PrintDeckApp : Application() {
    lateinit var prefs: Prefs
        private set
    lateinit var settings: Settings
        private set
    lateinit var printer: PrinterModel
        private set
    lateinit var alerts: AlertCenter
        private set
    lateinit var spools: SpoolStore
        private set
    lateinit var history: PrintHistory
        private set
    lateinit var maintenance: MaintenanceStore
        private set
    lateinit var library: LibraryModel
    lateinit var pcServer: com.printdeck.android.model.PcServer
        private set
    lateinit var explore: com.printdeck.android.model.ExploreModel
        private set
    /** The app's own browser for model sites; its tabs live as long as the app. */
    val browser by lazy { com.printdeck.android.ui.explore.SiteBrowser(this) }
    val undo = UndoHistory()
    /** A page an alert's button asks for; the app root switches tab and opens it. */
    val openPage = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
    fun open(place: uniffi.p1s_ffi.AlertPlace) {
        openPage.value = when (place) {
            uniffi.p1s_ffi.AlertPlace.CONTROLS -> "controls"
            uniffi.p1s_ffi.AlertPlace.DEVICE -> "device"
            uniffi.p1s_ffi.AlertPlace.MAINTENANCE -> "maintenance"
            uniffi.p1s_ffi.AlertPlace.SD_CARD -> "sdcard"
            uniffi.p1s_ffi.AlertPlace.SETTINGS -> "settings"
        }
    }
    val incoming = Incoming()
    /** The CAD tab's designs, opened the first time the tab is. */
    val cad by lazy { com.printdeck.android.model.cad.CadStore(this) }

    override fun onCreate() {
        super.onCreate()
        instance = this
        com.printdeck.android.model.Diagnostics.start(this)
        settings = Settings(this)
        prefs = Prefs(this, settings)
        printer = PrinterModel(this, prefs, SettingsStore(this))
        spools = SpoolStore(this, settings)
        history = PrintHistory(this, keep = { prefs.keepHistory }, spools = spools)
        maintenance = MaintenanceStore(this, history)
        alerts = AlertCenter(printer, prefs, settings, spools, maintenance, history)
        library = LibraryModel(this, printer, { alerts }, settings, undo)
        pcServer = com.printdeck.android.model.PcServer(this, prefs)
        printer.pcServer = pcServer
        explore = com.printdeck.android.model.ExploreModel(this, printer, library, settings, prefs) { h, port -> pcServer.pinnedFingerprint(h, port) }
        printer.onStatusChange = { previous, current ->
            history.observe(previous, current)
            spools.sync(current)
            library.statusChanged()
        }
        PrintNotifier.createChannel(this)
        printer.onFailureAlert = { finding, job -> PrintNotifier.postFailure(this, finding, job) }
    }

    companion object {
        lateinit var instance: PrintDeckApp
            private set
    }
}
