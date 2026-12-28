package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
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
import java.io.File

/**
 * A printer that never answers: 192.0.2.10 is a documentation address that
 * nothing on any network uses, so no real printer is contacted. Setup saves
 * it, the Printer tab waits and offers Check printer details, then More's
 * Trust the certificate again and Remove this printer both ask first, and
 * removing it brings setup back.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class PrinterSetupTest {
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
        File(dir, "android-setup2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun type(label: String, text: String) {
        val field = compose.onAllNodes(hasSetTextAction() and hasText(label, substring = true))[0]
        runCatching { field.performScrollTo() }
        field.performTextInput(text)
    }
    private fun tapText(text: String) {
        compose.runOnIdle { app.printer.dismissBanner() }
        val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }

    @Test
    fun printerThatNeverAnswers() {
        val intent = Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("setup.demo", 60_000)
            type("IP address", "192.0.2.10")
            type("Serial number", "01P00A000000000")
            type("Access code", "00000000")
            tapText("Connect")

            // The Printer tab waits, then offers to check the details.
            waitText("Check printer details", 90_000)
            shot("waiting")
            org.junit.Assert.assertFalse("The demo printer shouldn't be on", app.prefs.demoActive)

            // More: the certificate and Remove, each asking first.
            compose.onNodeWithTag("tab.more").performClick()
            tapText("Trust the printer's certificate again…")
            waitText("Trust the printer's certificate again?")
            shot("trust-confirm")
            tapText("Trust it again")
            tapText("Remove this printer")
            waitText("Remove this printer?")
            shot("remove-confirm")
            tapText("Remove")
            waitTag("setup.demo", 30_000)
            shot("setup-again")
        }
    }
}
