package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.PrintSpeed
import java.io.File

/**
 * The Printer tab's panels on the demo printer: camera, filament, conditions
 * (Heat to menus, speed, light), printer details, and Follow in 3D during a print.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class DashboardTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0
    private val s get() = app.printer.status.value

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-dashboard-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String, substring: Boolean = false) {
        clearNote(); val node = compose.onAllNodesWithText(text, substring = substring)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }

    @Test
    fun printerTabPanels() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { s?.hasData == true }

            // Camera: Start shows the live picture.
            clearNote()
            compose.onNodeWithTag("camera.toggle").performScrollTo().performClick()
            compose.waitUntil(60_000) { compose.onAllNodesWithContentDescription("Camera view of the print bed").fetchSemanticsNodes().isNotEmpty() }
            shot("camera-live")

            // Filament: the AMS with its humidity.
            waitText("AMS 1")
            waitText("Humidity")

            // Nozzle: the Heat to menu sets a preset, then Turn off.
            tapText("Nozzle")
            waitText("Turn off")
            shot("heat-menu")
            compose.onAllNodesWithText("PLA: ", substring = true)[0].performClick()
            compose.waitForIdle()
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 0f) > 150f }
            tapText("Nozzle")
            tapText("Turn off")
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 1f) < 1f }

            // Bed: More in Controls opens the Controls tab.
            tapText("Bed")
            tapText("More in Controls")
            waitTag("controls.scroll")
            compose.onNodeWithTag("tab.printer").performClick()
            waitTag("light.switch")

            // Speed picker.
            tapText("Speed")
            tapText("Sport")
            compose.waitUntil(30_000) { s?.speed == PrintSpeed.SPORT }
            tapText("Speed")
            tapText("Standard")
            compose.waitUntil(30_000) { s?.speed == PrintSpeed.STANDARD }

            // Light switch follows the printer.
            val light = s?.chamberLight == true
            clearNote()
            compose.onNodeWithTag("light.switch").performScrollTo().performClick()
            compose.waitUntil(30_000) { s?.chamberLight == !light }

            // Printer details.
            waitText("Nozzle size")
            waitText("Inserted")
            shot("printer-details")

            // Follow in 3D while printing, then stop.
            val (name, bytes) = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                f.name to app.printer.downloadFile(f.name)
            }
            app.incoming.open(com.printdeck.android.model.IncomingFile(name, bytes))
            waitTag("print.start", 30_000)
            compose.waitUntil(30_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasTestTag("print.start") and androidx.compose.ui.test.isEnabled()).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithTag("print.start").performClick()
            waitText("Upload and print")
            compose.onAllNodesWithText("Upload and print")[0].performClick()
            compose.waitUntil(120_000) { s?.jobActive == true }
            waitTag("job.follow3d", 60_000)
            clearNote()
            compose.onNodeWithTag("job.follow3d").performScrollTo().performClick()
            waitTag("viewer.screen", 60_000)
            shot("follow-3d")
            compose.onAllNodesWithContentDescription("Done")[0].performClick()
            compose.waitUntil(10_000) { !has("viewer.screen") }
            // Search everything offers Skip parts while printing, as on the iPad.
            compose.onNodeWithTag("open.search").performClick()
            waitTag("search.field")
            compose.onNodeWithTag("search.field").performTextInput("skip")
            waitTag("search.skip")
            compose.onNodeWithTag("search.skip").performClick()
            waitTag("skip.screen", 30_000)
            shot("skip-from-search")
            androidx.test.uiautomator.UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()
            compose.waitUntil(10_000) { !has("skip.screen") }

            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { s?.jobActive == false }
        }
    }
}
