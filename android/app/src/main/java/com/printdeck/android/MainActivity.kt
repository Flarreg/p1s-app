package com.printdeck.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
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

    override fun onResume() {
        super.onResume()
        app.printer.wake()
    }

    override fun onStop() {
        super.onStop()
        app.printer.saveStatusCache(force = true)
    }
}
