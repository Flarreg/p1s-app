package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * What needs attention: a job that failed with a printer error code shows the
 * printer's words and the code on the Printer tab and opens Device; Device's
 * Needs attention section lists a serious alert with its footer.
 */
@RunWith(AndroidJUnit4::class)
class AttentionTest {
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
        File(dir, "android-attention-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }

    @Test
    fun printerErrorAndAttentionSection() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // A job error with known words, then one without.
            app.printer.errorForTest = "0300_4000" to "The nozzle got too hot or too cold to keep printing."
            waitTag("alert.printerError", 30_000)
            waitText("The printer stopped with an error", 5_000)
            waitText("Printer code 0300-4000.", 5_000)
            shot("printer-error")
            app.printer.errorForTest = "0C00_8001" to null
            waitText("The printer reports error 0C00-8001.", 30_000)

            // It opens Device, as on the iPad.
            clearNote()
            compose.onNodeWithTag("alert.printerError").performScrollTo().performClick()
            waitTag("device.screen", 20_000)
            app.printer.errorForTest = null

            // Device's Needs attention: a serious alert, and printing asks once first.
            compose.runOnIdle { app.printer.setDemoConditionForTest(uniffi.p1s_ffi.DemoCondition.NO_SD_CARD, true) }
            waitText("Needs attention", 30_000)
            waitText("No SD card in the printer", 10_000)
            waitText("Starting a print asks you once first.", 10_000)
            shot("device-attention")
            assertTrue(app.alerts.current.value.any { it.id == "sd:missing" })
            compose.runOnIdle { app.printer.setDemoConditionForTest(uniffi.p1s_ffi.DemoCondition.NO_SD_CARD, false) }
            compose.waitUntil(30_000) { !hasText("Needs attention") }
            compose.onNodeWithTag("tab.printer").performClick()
            compose.waitUntil(30_000) { !has("alert.printerError") }
        }
    }
}
