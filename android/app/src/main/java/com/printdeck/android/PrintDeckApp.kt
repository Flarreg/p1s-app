package com.printdeck.android

import android.app.Application
import com.printdeck.android.model.AlertCenter
import com.printdeck.android.model.Incoming
import com.printdeck.android.model.Prefs
import com.printdeck.android.model.PrinterModel
import com.printdeck.android.model.SettingsStore

/** Owns the app's long-lived objects. One printer connection for the whole app. */
class PrintDeckApp : Application() {
    lateinit var prefs: Prefs
        private set
    lateinit var printer: PrinterModel
        private set
    lateinit var alerts: AlertCenter
        private set
    val incoming = Incoming()

    override fun onCreate() {
        super.onCreate()
        instance = this
        prefs = Prefs(this)
        printer = PrinterModel(this, prefs, SettingsStore(this))
        alerts = AlertCenter(printer, prefs)
    }

    companion object {
        lateinit var instance: PrintDeckApp
            private set
    }
}
