package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.graphics.ImageBitmap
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
import com.printdeck.android.model.PrintHistory
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.ui.explore.RemoteThumbs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings pages with their own actions: Storage (model pictures, temporary
 * files), Print history (keep, clear), Print defaults (a choice and Reset
 * print defaults, and the 3D preview's Sliced files open on reaching the
 * viewer), the Demo printer's pace and the bottom bar's Open on.
 */
@RunWith(AndroidJUnit4::class)
class SettingsPagesTest {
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
        File(dir, "android-pages-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun tapText(t: String) { clearNote(); compose.onAllNodesWithText(t)[0].performScrollTo().performClick(); compose.waitForIdle() }
    /** A choice row: its title can also head the section above it, so the row is the last one with that text. */
    private fun choose(row: String, option: String) {
        clearNote(); lastText(row).performScrollTo().performClick(); compose.waitForIdle()
        lastText(option).performClick(); compose.waitForIdle()
    }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun open(page: String) {
        compose.onNodeWithTag("tab.more").performClick()
        compose.runOnIdle { app.openPage.value = "settings:$page" }
        waitTag("settings.open.$page", 20_000)
    }
    private fun leave() { back(); back(); compose.runOnIdle { app.openPage.value = null } }

    @Test
    fun pagesWithActions() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Storage: model pictures and temporary files.
            compose.runOnIdle { RemoteThumbs.putForTest("test://picture", ImageBitmap(64, 64)) }
            val junk = File(app.cacheDir, "left-over.tmp").apply { writeBytes(ByteArray(50_000)) }
            open("STORAGE")
            assertTrue(hasText("Model pictures"))
            shot("storage")
            compose.onNodeWithTag("storage.pictures").performScrollTo().performClick()
            compose.waitUntil(5_000) { RemoteThumbs.count == 0 }
            compose.onNodeWithTag("storage.temp").performScrollTo().performClick()
            compose.waitUntil(5_000) { !junk.exists() }
            // Reset all settings asks first, then puts options back and keeps the printer.
            compose.runOnIdle { app.prefs.set("pref.density", "compact") }
            clearNote()
            compose.onAllNodesWithText("Reset all settings")[0].performScrollTo().performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithText("Reset all settings?").fetchSemanticsNodes().isNotEmpty() }
            lastText("Reset all settings").performClick()
            compose.waitUntil(5_000) { app.prefs.string("pref.density", "comfortable") == "comfortable" }
            assertTrue(app.printer.settings.value != null)
            leave()

            // Print history: keep it or not, and Clear asks first.
            val now = System.currentTimeMillis()
            compose.runOnIdle {
                app.history.clear()
                app.history.addForTest(listOf(
                    PrintHistory.Entry(name = "One", started = now - 600_000, ended = now - 60_000, outcome = PrintHistory.Outcome.FINISHED, totalLayers = 10u, errorCode = null),
                    PrintHistory.Entry(name = "Two", started = now - 900_000, ended = now - 120_000, outcome = PrintHistory.Outcome.FINISHED, totalLayers = 10u, errorCode = null),
                ))
            }
            open("HISTORY")
            compose.onNodeWithTag("pref.pref.history.keep").performScrollTo().performClick()
            compose.waitUntil(5_000) { !app.prefs.keepHistory }
            compose.onNodeWithTag("pref.pref.history.keep").performScrollTo().performClick()
            compose.waitUntil(5_000) { app.prefs.keepHistory }
            tapText("Clear print history")
            lastText("Clear 2 prints").performClick()
            compose.waitUntil(5_000) { app.history.entries.value.isEmpty() }
            leave()

            // Print defaults: timelapse on, then Reset print defaults puts it back.
            open("PRINTING")
            val before = app.settings.boolOr(com.printdeck.android.model.PrintDefaults.timelapse, uniffi.p1s_ffi.defaultPrintRequest(1u).timelapse)
            // The fifth switch on the page: Use the AMS, bed leveling, flow, vibration, Timelapse.
            compose.onAllNodes(androidx.compose.ui.test.isToggleable())[4].performScrollTo().performClick()
            compose.waitUntil(5_000) { app.settings.boolOr(com.printdeck.android.model.PrintDefaults.timelapse, before) != before }
            tapText("Reset print defaults")
            lastText("Reset").performClick()
            compose.waitUntil(5_000) { app.settings.boolOr(com.printdeck.android.model.PrintDefaults.timelapse, before) == before }
            // 3D preview: sliced files open on the print path.
            choose("Sliced files open on", "The print path")
            assertEquals("layers", app.prefs.string("pref.viewer.startMode", "model"))
            choose("Play speed", "Fast (30 layers a second)")
            shot("print-defaults")
            leave()
            val (name, bytes) = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                f.name to app.printer.downloadFile(f.name)
            }
            compose.runOnIdle { app.incoming.open(IncomingFile(name, bytes)) }
            waitTag("print.view3d", 60_000)
            compose.onNodeWithTag("print.view3d").performScrollTo().performClick()
            waitTag("viewer.screen", 30_000)
            waitTag("viewer.layer", 60_000)   // the layer bar: it opened on the print path
            shot("opened-on-path")
            compose.onAllNodesWithContentDescription("Done")[0].performClick()
            back()
            compose.runOnIdle { app.prefs.remove(listOf("pref.viewer.startMode", "pref.viewer.playSpeed")) }

            // Demo printer pace.
            open("DEMO")
            choose("Pace", "Real time")
            assertEquals(uniffi.p1s_ffi.DemoPace.REAL_TIME, app.printer.demoPace())
            choose("Pace", "10× faster")
            assertEquals(uniffi.p1s_ffi.DemoPace.QUICK, app.printer.demoPace())
            leave()

            // Bottom bar › Open on: the next start opens on Prints.
            open("TABS")
            choose("Open on", "Prints")
            assertEquals("PRINTS", app.prefs.string("pref.sidebar.start", "PRINTER"))
            leave()
        }
        // A fresh start lands on Prints.
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.prints", 60_000)
            compose.waitUntil(20_000) { hasText("Print a file") }
            compose.runOnIdle { app.prefs.remove(listOf("pref.sidebar.start")) }
            assertFalse(app.prefs.string("pref.sidebar.start", "PRINTER") == "PRINTS")
        }
    }
}
