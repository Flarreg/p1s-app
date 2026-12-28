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
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.foundation.layout.consumeWindowInsets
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
    MODELS("Models", Icons.Outlined.ViewInAr),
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

    // A confirmation taps, an error buzzes, as on the iPad.
    BuzzOn(banner) { _, b -> b?.let { if (it.isError) androidx.compose.ui.hapticfeedback.HapticFeedbackType.Reject else androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm } }
    LaunchedEffect(banner) {
        val b = banner ?: return@LaunchedEffect
        val undo = b.undo
        val r = snackbar.showSnackbar(b.text, actionLabel = if (undo != null) "Undo" else null,
            duration = if (b.isError || undo != null) SnackbarDuration.Long else SnackbarDuration.Short)
        if (r == androidx.compose.material3.SnackbarResult.ActionPerformed && undo != null) app.undo.undo(undo)
        printer.dismissBanner()
    }

    if (settings == null && !startingDemo) {
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { pad ->
            Box(Modifier.padding(pad)) { SetupScreen(app, firstRun = true, onDone = {}) }
        }
        return
    }

    GateHost(app)
    // Critical printer problems and failure detection's alerts, full screen from any screen.
    com.printdeck.android.ui.alerts.CriticalAlertPopup(app)
    com.printdeck.android.ui.alerts.WatchAlertScreen(app)
    // What an Explore print can ask, wherever it was started from.
    var exploreSettings by remember { mutableStateOf(false) }
    com.printdeck.android.ui.explore.ExploreDialogs(app) { exploreSettings = true }
    if (exploreSettings) com.printdeck.android.ui.explore.ExploreSettingsDialog(app) { exploreSettings = false }
    // The app's browser for model sites, over everything while it's open.
    if (app.browser.presented) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { app.browser.presented = false },
            properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) { com.printdeck.android.ui.explore.SiteBrowserScreen(app, app.browser) }
    }

    if (isCoverWindow()) {
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { pad ->
            Box(Modifier.padding(pad)) { CoverScreen(app) }
        }
        return
    }

    // Settings › Bottom bar: the order of the tabs and which show, as the iPad's sidebar
    // settings. Printer and More always show, since More holds everything else.
    val barPrefs by app.prefs.changes.collectAsStateWithLifecycle()
    val tabs = androidx.compose.runtime.remember(barPrefs) { barTabs(app) }
    // Settings › Bottom bar › Open on.
    var tab by rememberSaveable { mutableStateOf(runCatching { Tab.valueOf(app.prefs.string("pref.sidebar.start", "PRINTER")) }.getOrDefault(Tab.PRINTER)) }
    BuzzOn(tab) { _, _ -> androidx.compose.ui.hapticfeedback.HapticFeedbackType.SegmentTick }
    // A tab hidden in Settings › Bottom bar can't stay open.
    androidx.compose.runtime.LaunchedEffect(tabs) { if (tab !in tabs) tab = Tab.PRINTER }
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
    // An alert's "Open …" button: switch to the tab that holds the page; the tab opens it.
    val openReq by app.openPage.collectAsStateWithLifecycle()
    androidx.compose.runtime.LaunchedEffect(openReq) {
        when (openReq) {
            null, "search" -> {}
            "skip" -> tab = Tab.PRINTER
            "controls" -> { tab = Tab.CONTROLS; app.openPage.value = null }
            "sdcard", "queue", "history" -> tab = Tab.PRINTS
            "playground" -> tab = Tab.CONTROLS
            else -> when {
                openReq!!.startsWith("tab:") -> { tab = runCatching { Tab.valueOf(openReq!!.removePrefix("tab:")) }.getOrDefault(tab); app.openPage.value = null }
                openReq!!.startsWith("model:") || openReq == "import" || openReq == "explore" -> tab = Tab.MODELS
                else -> tab = Tab.MORE
            }
        }
    }
    if (openReq == "search") com.printdeck.android.ui.search.SearchScreen(app) { if (app.openPage.value == "search") app.openPage.value = null }

    val wide = LocalConfiguration.current.screenWidthDp >= 600
    // Settings › Appearance › Badges in the bottom bar, as on the iPad's
    // sidebar: print progress on Printer, waiting prints on Prints, and the
    // alert count (coloured by the worst) on More, where Device lives.
    val settingsVersion by app.settings.version.collectAsStateWithLifecycle()
    val showBadges = androidx.compose.runtime.remember(settingsVersion) { app.settings.bool(com.printdeck.android.model.SettingKey.sidebarBadges) }
    val barStatus by app.printer.status.collectAsStateWithLifecycle()
    val barQueue by app.library.queue.collectAsStateWithLifecycle()
    val barAlerts by app.alerts.current.collectAsStateWithLifecycle()
    val statusColors = com.printdeck.android.ui.theme.LocalStatusColors.current
    val tabIcon: @Composable (Tab) -> Unit = { t ->
        val badge: Pair<String, androidx.compose.ui.graphics.Color?>? = if (!showBadges) null else when (t) {
            Tab.PRINTER -> barStatus?.takeIf { it.jobActive }?.percent?.let { "$it%" to null }
            Tab.PRINTS -> barQueue.count { it.state is uniffi.p1s_ffi.QueueState.Waiting }.takeIf { it > 0 }?.let { "$it" to null }
            Tab.MORE -> barAlerts.takeIf { it.isNotEmpty() }?.let { list ->
                val worst = when {
                    list.any { it.level == uniffi.p1s_ffi.AlertLevel.CRITICAL } -> statusColors.red
                    list.any { it.level == uniffi.p1s_ffi.AlertLevel.SERIOUS } -> statusColors.orange
                    else -> statusColors.yellow
                }
                "${list.size}" to worst
            }
            else -> null
        }
        if (badge == null) Icon(t.icon, contentDescription = null)
        else androidx.compose.material3.BadgedBox(badge = {
            androidx.compose.material3.Badge(
                containerColor = badge.second ?: MaterialTheme.colorScheme.secondaryContainer,
                contentColor = if (badge.second == statusColors.yellow) androidx.compose.ui.graphics.Color.Black
                    else if (badge.second != null) androidx.compose.ui.graphics.Color.White else MaterialTheme.colorScheme.onSecondaryContainer,
                modifier = Modifier.testTag("badge.${t.name.lowercase()}"),
            ) { Text(badge.first) }
        }) { Icon(t.icon, contentDescription = null) }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            if (!wide) {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    tabs.forEach { t ->
                        NavigationBarItem(
                            selected = tab == t,
                            onClick = { tab = t },
                            icon = { tabIcon(t) },
                            label = { Text(t.title) },
                            modifier = Modifier.testTag("tab.${t.name.lowercase()}"),
                        )
                    }
                }
            }
        },
    ) { pad ->
        // consumeWindowInsets: screens that add the status or navigation bar
        // space themselves don't add it a second time inside the bar.
        Row(Modifier.fillMaxSize().padding(pad).consumeWindowInsets(pad)) {
            if (wide) {
                NavigationRail(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    tabs.forEach { t ->
                        NavigationRailItem(
                            selected = tab == t,
                            onClick = { tab = t },
                            icon = { tabIcon(t) },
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
                    Tab.MODELS -> com.printdeck.android.ui.models.ModelsScreen(app)
                    Tab.PRINTS -> PrintsScreen(app, onStarted = { tab = Tab.PRINTER }, onOpenLibrary = { tab = Tab.MODELS })
                    Tab.MORE -> MoreScreen(app, onOpenControls = { tab = Tab.CONTROLS })
                }
            }
        }
    }
}

/** The bottom bar's tabs in the order chosen in Settings › Bottom bar, without hidden ones. */
fun barTabs(app: PrintDeckApp): List<Tab> {
    val order = app.prefs.string("pref.tabs.order", "").split(',').mapNotNull { n -> Tab.entries.firstOrNull { it.name == n } }
    val all = (order + Tab.entries.filter { it !in order }).filter { it != Tab.MORE } + Tab.MORE
    val hidden = app.prefs.string("pref.tabs.hidden", "").split(',').toSet()
    return all.filter { it == Tab.PRINTER || it == Tab.MORE || it.name !in hidden }
}
