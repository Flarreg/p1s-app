package com.printdeck.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.model.Appearance
import com.printdeck.android.ui.AppRoot
import com.printdeck.android.ui.theme.PrintDeckTheme

class MainActivity : ComponentActivity() {
    private val app get() = application as PrintDeckApp

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Tests start straight into the demo printer.
        if (intent?.getBooleanExtra("demo", false) == true && !app.printer.isDemo) {
            app.printer.startDemoFromTest()
        }
        takeIntent(intent)
        setContent {
            val appearance by app.prefs.appearance.collectAsStateWithLifecycle()
            val dark = appearance != Appearance.LIGHT
            enableEdgeToEdge(
                statusBarStyle = if (dark) SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                else SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
                navigationBarStyle = if (dark) SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                else SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
            )
            PrintDeckTheme(appearance) {
                AppRoot(app)
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        takeIntent(intent)
    }

    /** A 3MF opened or shared from another app goes to the print screen. */
    private fun takeIntent(intent: android.content.Intent?) {
        val uri: android.net.Uri = when (intent?.action) {
            android.content.Intent.ACTION_VIEW -> intent.data
            android.content.Intent.ACTION_SEND ->
                if (android.os.Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(android.content.Intent.EXTRA_STREAM, android.net.Uri::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(android.content.Intent.EXTRA_STREAM)
            else -> null
        } ?: return
        lifecycleScope.launch {
            try {
                app.incoming.open(com.printdeck.android.model.Incoming.read(this@MainActivity, uri))
            } catch (e: Exception) {
                app.printer.show(e.message ?: "The file couldn't be opened.", true)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        app.printer.wake()
        // Back in the app: the live status takes over from the reminder.
        com.printdeck.android.model.PrintNotifier.cancel(this)
    }

    override fun onStop() {
        super.onStop()
        app.printer.saveStatusCache(force = true)
        app.library.commitPendingRemovals()
        com.printdeck.android.model.PrintNotifier.scheduleIfPrinting(this, app.printer.status.value, app.prefs.notifyWhenDue)
    }
}
