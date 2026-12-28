package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.JobState
import java.io.File

/**
 * The Ready to print sheet for a file caught in the browser or brought in:
 * what it is, Not now keeps it in the library, Print sends it to the printer.
 */
@RunWith(AndroidJUnit4::class)
class ReadyToPrintTest {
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
        File(dir, "android-ready-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }

    @Test
    fun readySheetNotNowAndPrint() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            app.prefs.previewBeforePrint = true
            val (name, bytes) = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                f.name to app.printer.downloadFile(f.name)
            }

            // Not now: nothing goes to the printer, and the file stays in the library.
            app.explore.importAndPrint(bytes, name, null)
            waitTag("ready.screen", 60_000)
            waitText("Ready to print", 5_000)
            waitText("Already sliced in the file", 5_000)
            waitText("is saved in your library either way", 5_000)
            shot("ready-sheet")
            lastText("Not now").performClick()
            compose.waitUntil(10_000) { !has("ready.screen") }
            assertTrue(app.printer.status.value?.jobActive != true)
            compose.waitUntil(10_000) { app.library.models.value.any { it.name.contains("calibration", ignoreCase = true) } }

            // Print: it goes to the printer.
            app.explore.importAndPrint(bytes, name, null)
            waitTag("ready.screen", 60_000)
            compose.onNodeWithTag("ready.print").performClick()
            compose.waitUntil(10_000) { !has("ready.screen") }
            compose.waitUntil(120_000) {
                if (hasText("Plate is clear, print")) lastText("Plate is clear, print").performClick()
                app.printer.status.value?.jobActive == true
            }
            shot("printing")
            app.printer.perform("Stop", success = "Print stopped") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            assertTrue(app.printer.status.value?.state != JobState.PRINTING)
        }
    }
}
