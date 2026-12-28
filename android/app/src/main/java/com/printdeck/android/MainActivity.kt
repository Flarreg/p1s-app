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
        // Settings › Dashboard › Keep the screen on.
        lifecycleScope.launch {
            kotlinx.coroutines.flow.combine(app.printer.status, app.prefs.changes) { s, _ -> s?.jobActive == true }.collect { printing ->
                val keep = when (app.prefs.string("pref.keepAwake", "never")) { "always" -> true; "whilePrinting" -> printing; else -> false }
                if (keep) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
        setContent {
            val appearance by app.prefs.appearance.collectAsStateWithLifecycle()
            val dark = appearance != Appearance.LIGHT
            enableEdgeToEdge(
                statusBarStyle = if (dark) SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                else SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
                navigationBarStyle = if (dark) SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                else SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
            )
            val changes by app.prefs.changes.collectAsStateWithLifecycle()
            val sv by app.settings.version.collectAsStateWithLifecycle()
            val look = androidx.compose.runtime.remember(changes, sv) {
                com.printdeck.android.ui.theme.Look(
                    accent = com.printdeck.android.ui.settings.ACCENTS.firstOrNull { it.first == app.prefs.string("pref.accent", "green") }?.second,
                    trueBlack = app.settings.bool(com.printdeck.android.model.SettingKey.trueBlack),
                    safeAlerts = app.settings.string(com.printdeck.android.model.SettingKey.alertColors) == "safe",
                    textScale = when (app.settings.string(com.printdeck.android.model.SettingKey.textSize)) { "small" -> 0.9f; "large" -> 1.15f; "xlarge" -> 1.3f; else -> 1f },
                    tinted = app.prefs.string("pref.background", "plain") == "tinted",
                    glass = app.prefs.string("pref.surface", "glass") == "glass",
                    tint = app.settings.double(com.printdeck.android.model.SettingKey.tintStrength).toFloat(),
                    compact = app.prefs.string("pref.density", "comfortable") == "compact",
                    reducedMotion = app.prefs.string("pref.motion", "full") == "reduced" ||
                        android.provider.Settings.Global.getFloat(contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f,
                    haptics = app.prefs.bool("pref.haptics", true),
                    rounded = app.settings.string(com.printdeck.android.model.SettingKey.fontStyle) == "rounded",
                )
            }
            PrintDeckTheme(appearance, look) {
                AppRoot(app)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        com.printdeck.android.model.Diagnostics.setForeground(true)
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
        com.printdeck.android.model.Diagnostics.setForeground(false)
        app.printer.saveStatusCache(force = true)
        app.library.commitPendingRemovals()
        com.printdeck.android.model.PrintNotifier.scheduleIfPrinting(this, app.printer.status.value, app.prefs.notifyWhenDue)
    }
}
