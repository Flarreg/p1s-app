package com.printdeck.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.Print
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.ui.controls.ControlsScreen
import com.printdeck.android.ui.cover.CoverScreen
import com.printdeck.android.ui.dashboard.DashboardScreen
import com.printdeck.android.ui.more.MoreScreen
import com.printdeck.android.ui.print.GateHost
import com.printdeck.android.ui.print.PrintScreen
import com.printdeck.android.ui.print.PrintsScreen
import com.printdeck.android.ui.setup.SetupScreen

enum class Tab(val title: String, val icon: ImageVector) {
    PRINTER("Printer", Icons.Outlined.Dashboard),
    CONTROLS("Controls", Icons.Outlined.Tune),
    PRINTS("Prints", Icons.Outlined.Print),
    MORE("More", Icons.Outlined.MoreHoriz),
}

/**
 * The Razr's cover screen is a small square window; the inside screen is a
 * tall phone. The layout goes by the window it's given, not by fixed sizes.
 */
@Composable
fun isCoverWindow(): Boolean {
    val c = LocalConfiguration.current
    return c.screenWidthDp < 600 && c.screenHeightDp < 560
}

@Composable
fun AppRoot(app: PrintDeckApp) {
    val printer = app.printer
    val settings by printer.settings.collectAsStateWithLifecycle()
    val startingDemo by printer.startingDemo.collectAsStateWithLifecycle()
    val banner by printer.banner.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }

    LaunchedEffect(banner) {
        val b = banner ?: return@LaunchedEffect
        snackbar.showSnackbar(b.text, duration = if (b.isError) SnackbarDuration.Long else SnackbarDuration.Short)
        printer.dismissBanner()
    }

    if (settings == null && !startingDemo) {
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { pad ->
            Box(Modifier.padding(pad)) { SetupScreen(app, firstRun = true, onDone = {}) }
        }
        return
    }

    GateHost(app)

    if (isCoverWindow()) {
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { pad ->
            Box(Modifier.padding(pad)) { CoverScreen(app) }
        }
        return
    }

    var tab by rememberSaveable { mutableStateOf(Tab.PRINTER) }
    val incoming by app.incoming.file.collectAsStateWithLifecycle()
    incoming?.let { f ->
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { pad ->
            Box(Modifier.padding(pad)) {
                PrintScreen(app, f, onClose = { app.incoming.clear() }, onStarted = { app.incoming.clear(); tab = Tab.PRINTER })
            }
        }
        return
    }
    BackHandler(enabled = tab != Tab.PRINTER) { tab = Tab.PRINTER }
    val wide = LocalConfiguration.current.screenWidthDp >= 600

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            if (!wide) {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    Tab.entries.forEach { t ->
                        NavigationBarItem(
                            selected = tab == t,
                            onClick = { tab = t },
                            icon = { Icon(t.icon, contentDescription = null) },
                            label = { Text(t.title) },
                            modifier = Modifier.testTag("tab.${t.name.lowercase()}"),
                        )
                    }
                }
            }
        },
    ) { pad ->
        Row(Modifier.fillMaxSize().padding(pad)) {
            if (wide) {
                NavigationRail(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    Tab.entries.forEach { t ->
                        NavigationRailItem(
                            selected = tab == t,
                            onClick = { tab = t },
                            icon = { Icon(t.icon, contentDescription = null) },
                            label = { Text(t.title) },
                            modifier = Modifier.testTag("tab.${t.name.lowercase()}"),
                        )
                    }
                }
            }
            Box(Modifier.weight(1f).fillMaxSize()) {
                when (tab) {
                    Tab.PRINTER -> DashboardScreen(
                        app,
                        onOpenControls = { tab = Tab.CONTROLS },
                        onOpenSettings = { tab = Tab.MORE },
                        onStartPrint = { tab = Tab.PRINTS },
                    )
                    Tab.CONTROLS -> ControlsScreen(app)
                    Tab.PRINTS -> PrintsScreen(app, onStarted = { tab = Tab.PRINTER })
                    Tab.MORE -> MoreScreen(app)
                }
            }
        }
    }
}
