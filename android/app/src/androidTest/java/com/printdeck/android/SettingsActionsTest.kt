package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import android.view.WindowManager
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import uniffi.p1s_ffi.ConnectionState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings that change what the app does, each checked where it shows:
 * °F/°C on the Printer tab, the Dashboard's show switches, Keep the screen on,
 * the demo printer going offline and coming back (saved status, reconnecting),
 * Try the alerts raising an alert card, and Reset all settings.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class SettingsActionsTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-settings2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) {
        clearNote(); val node = compose.onNodeWithTag(tag)
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }
    private fun tapText(text: String) {
        clearNote(); val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() } // menus and dialogs have nothing to scroll
        node.performClick(); compose.waitForIdle()
    }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun openSettings(page: String) {
        compose.onNodeWithTag("tab.more").performClick()
        compose.runOnIdle { app.openPage.value = "settings:$page" }
        waitTag("settings.open.$page", 20_000)
    }
    private fun leaveSettings() { back(); back() }
    private fun printerTab() { compose.onNodeWithTag("tab.printer").performClick(); waitTag("dashboard.scroll") }

    @Test
    fun settingsChangeTheApp() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) { scenario ->
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Units: Celsius shows °C on the Printer tab, then back to Fahrenheit.
            openSettings("UNITS")
            tapText("Celsius")
            compose.waitUntil(5_000) { !app.prefs.fahrenheit.value }
            leaveSettings()
            printerTab()
            waitText("°C")
            shot("celsius")
            openSettings("UNITS")
            tapText("Fahrenheit")
            compose.waitUntil(5_000) { app.prefs.fahrenheit.value }
            leaveSettings()
            printerTab()
            waitText("°F")

            // Dashboard: hide the camera and the fans, check, then show them again.
            assertTrue(has("camera.toggle"))
            openSettings("DASHBOARD")
            tap("pref.pref.dashboard.camera")
            tap("pref.pref.dashboard.fans")
            leaveSettings()
            printerTab()
            compose.waitUntil(10_000) { !has("camera.toggle") && !hasText("Part fan") }
            shot("dashboard-trimmed")
            openSettings("DASHBOARD")
            tap("pref.pref.dashboard.camera")
            tap("pref.pref.dashboard.fans")

            // Keep the screen on: Always sets the window flag; Never clears it.
            compose.onAllNodesWithText("Keep the screen on")[0].performScrollTo().performClick()
            tapText("Always")
            var keepOn = false
            compose.waitUntil(10_000) {
                scenario.onActivity { keepOn = it.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 }
                keepOn
            }
            compose.onAllNodesWithText("Keep the screen on")[0].performScrollTo().performClick()
            tapText("Never")
            compose.waitUntil(10_000) {
                scenario.onActivity { keepOn = it.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 }
                !keepOn
            }
            leaveSettings()
            printerTab()
            waitTag("camera.toggle")

            // Demo printer: go offline for 15 seconds; the strip says so, then it reconnects.
            openSettings("DEMO")
            tapText("Go offline for 15 seconds")
            leaveSettings()
            printerTab()
            compose.waitUntil(30_000) { app.printer.connection.value !is ConnectionState.Connected || has("connection.strip") }
            waitTag("connection.strip", 30_000)
            shot("offline")
            compose.waitUntil(90_000) { app.printer.connection.value is ConnectionState.Connected && !has("connection.strip") }

            // Try the alerts: SD card out raises an alert on the Printer tab.
            openSettings("DEMO")
            tapText("Try the alerts")
            waitTag("demo.alerts")
            tap("demo.condition.NO_SD_CARD")
            tapText("Done")
            leaveSettings()
            printerTab()
            compose.waitUntil(30_000) { hasText("SD card") }
            shot("alert-sd-card")
            openSettings("DEMO")
            tapText("Try the alerts")
            waitTag("demo.alerts")
            tap("demo.condition.NO_SD_CARD")
            tapText("Done")
            leaveSettings()

            // Bottom bar: hide Controls (it moves to More and still opens), move Prints up, then restore.
            openSettings("TABS")
            tap("tabs.show.controls")
            compose.onAllNodesWithContentDescription("Move Prints up")[0].performClick()
            compose.waitForIdle()
            shot("bottom-bar-settings")
            compose.waitUntil(5_000) { !has("tab.controls") }
            assertTrue(app.prefs.string("pref.tabs.order", "").contains("PRINTS,MODELS"))
            leaveSettings()
            waitTag("more.tab.controls")
            tap("more.tab.controls")
            waitTag("controls.scroll")
            shot("controls-from-more")
            openSettings("TABS")
            tapText("Restore the default order")
            compose.waitUntil(5_000) { has("tab.controls") }
            leaveSettings()

            // Diagnostics: a crash report shows, opens, and Delete all reports asks first.
            File(File(app.filesDir, "diagnostics").apply { mkdirs() }, "test-report.txt").writeText("Test crash report\nat a test line")
            openSettings("DIAGNOSTICS")
            waitText("Test crash report")
            tapText("Test crash report")
            waitText("at a test line")
            shot("crash-report")
            tapText("Close")
            tapText("This session's log")
            tapText("Close")
            tapText("Delete all reports")
            waitText("Delete all crash reports?")
            compose.onAllNodes(androidx.compose.ui.test.hasText("Delete ", substring = true) and
                androidx.compose.ui.test.hasText("all", substring = true).not() and androidx.compose.ui.test.hasClickAction())[0].performClick()
            waitText("No crashes recorded.")
            leaveSettings()

            // About.
            openSettings("ABOUT")
            waitText("Control and print for the Bambu Lab P1S")
            shot("about")
            leaveSettings()

            // Reset all settings: a changed accent and density go back to the defaults.
            openSettings("APPEARANCE")
            tap("accent.blue")
            compose.waitUntil(5_000) { app.prefs.string("pref.accent", "green") == "blue" }
            compose.onAllNodesWithText("Density")[0].performScrollTo().performClick()
            tapText("Compact")
            compose.waitUntil(5_000) { app.prefs.string("pref.density", "comfortable") == "compact" }
            shot("compact")
            // Text size, font and pure black, then Reset all settings below puts them back.
            tap("setting.pref.look.textSize")
            tapText("Larger")
            compose.waitUntil(5_000) { app.settings.string(com.printdeck.android.model.SettingKey.textSize) == "large" }
            tap("setting.pref.look.fontStyle")
            tapText("Rounded")
            compose.waitUntil(5_000) { app.settings.string(com.printdeck.android.model.SettingKey.fontStyle) == "rounded" }
            val black = app.settings.bool(com.printdeck.android.model.SettingKey.trueBlack)
            tap("setting.pref.look.trueBlack")
            compose.waitUntil(5_000) { app.settings.bool(com.printdeck.android.model.SettingKey.trueBlack) == !black }
            shot("larger-rounded")
            leaveSettings()
            openSettings("STORAGE")
            tapText("Clear temporary files")
            tapText("Reset all settings")
            waitText("Reset all settings?")
            compose.onAllNodesWithText("Reset all settings")[1].performClick()
            compose.waitForIdle()
            assertEquals("green", app.prefs.string("pref.accent", "green"))
            assertEquals("comfortable", app.prefs.string("pref.density", "comfortable"))
            assertEquals("system", app.settings.string(com.printdeck.android.model.SettingKey.textSize))
            assertEquals("default", app.settings.string(com.printdeck.android.model.SettingKey.fontStyle))
        }
    }
}
