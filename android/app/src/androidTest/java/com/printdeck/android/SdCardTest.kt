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
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The printer's SD card on the Prints tab: save a file to the library, print
 * one again (asks first, then the printer starts it), and delete one (asks
 * first), on the demo printer.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class SdCardTest {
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
        File(dir, "android-sdcard-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String) {
        clearNote(); val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }
    private fun menuFor(name: String) {
        clearNote()
        val b = compose.onAllNodesWithContentDescription("Actions for $name")[0]
        runCatching { b.performScrollTo() }; b.performClick(); compose.waitForIdle()
    }
    private fun files() = kotlinx.coroutines.runBlocking { app.printer.listFiles().filter { !it.isDir } }

    @Test
    fun saveReprintAndDelete() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.prints").performClick()
            compose.onNodeWithTag("prints.tab.2").performClick()
            waitText(".3mf", 30_000)
            shot("sd-card")

            // Save the calibration cube to the library.
            val cube = files().first { it.name.contains("calibration-cube") }.name
            menuFor(cube)
            tapText("Save to library")
            compose.waitUntil(60_000) { app.library.models.value.any { it.name.startsWith("calibration-cube") } }

            // Delete the pen holder: asks first.
            val pen = files().first { it.name.contains("pen-holder") }.name
            menuFor(pen)
            tapText("Delete from SD card")
            waitText("Delete $pen?")
            shot("delete-confirm")
            compose.onAllNodesWithText("Delete from SD card")[0].performClick()
            compose.waitUntil(30_000) { files().none { it.name == pen } }

            // Print the cube again from the card: asks first, then the printer starts it.
            menuFor(cube)
            tapText("Print again")
            waitText("Print $cube again?")
            shot("reprint-confirm")
            compose.onAllNodesWithText("Print again")[0].performClick()
            compose.waitUntil(120_000) { app.printer.status.value?.jobActive == true }
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
        }
    }
}
