package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings › Saved printers: add a second printer, switch between them, forget
 * one; and the Printer details page showing the saved details. The addresses
 * are documentation-only (192.0.2.x), so nothing is ever reached.
 */
@RunWith(AndroidJUnit4::class)
class SavedPrintersTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0
    private val a = "01P00A000000001"
    private val b = "01P00A000000002"

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-printers-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun type(label: String, text: String) {
        val field = compose.onAllNodes(hasSetTextAction() and hasText(label, substring = true))[0]
        runCatching { field.performScrollTo() }
        field.performTextInput(text)
    }
    private fun tapText(text: String) {
        compose.runOnIdle { app.printer.dismissBanner() }
        val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }
        node.performClick(); compose.waitForIdle()
    }
    private fun details(name: String, host: String, serial: String, code: String) {
        type("Name (optional)", name); type("IP address", host); type("Serial number", serial); type("Access code", code)
    }

    @Test
    fun addSwitchAndForget() {
        val intent = Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("setup.demo", 60_000)
            details("Workshop", "192.0.2.10", a, "12345678")
            tapText("Connect")
            waitTag("tab.more", 30_000)
            assertEquals(a, app.printer.settings.value?.serial)

            // Saved printers: the first one, connected now.
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:PRINTERS" }
            waitTag("settings.open.PRINTERS", 20_000)
            waitTag("printer.$a")
            waitText("Connected now")

            // Add another: it's saved and connected.
            tapText("Add a printer")
            waitText("Add a printer")
            details("Garage", "192.0.2.11", b, "87654321")
            tapText("Save and reconnect")
            compose.waitUntil(20_000) { app.printer.settings.value?.serial == b }
            waitTag("printer.$b", 20_000)
            waitTag("printer.$a", 5_000)
            shot("two-printers")

            // Switch back to the first; it asks first.
            compose.onNodeWithTag("printer.$a").performScrollTo().performClick()
            waitText("Switch to Workshop?", 10_000)
            tapText("Switch")
            compose.waitUntil(20_000) { app.printer.settings.value?.serial == a }

            // Forget the other with a long press; it asks first.
            compose.onNodeWithTag("printer.$b").performScrollTo().performTouchInput { longClick() }
            waitText("Forget", 5_000)
            tapText("Forget")
            waitText("Forget Garage?", 5_000)
            shot("forget")
            compose.onAllNodesWithText("Forget")[compose.onAllNodesWithText("Forget").fetchSemanticsNodes().size - 1].performClick()
            compose.waitUntil(10_000) { !has("printer.$b") }
            assertEquals(listOf(a), app.printer.savedPrinters().map { it.serial })

            // Printer details shows what's saved for the one in use.
            compose.onAllNodesWithContentDescription("Back")[0].performClick()
            compose.onAllNodesWithContentDescription("Back")[0].performClick()
            compose.runOnIdle { app.openPage.value = null }
            tapText("Printer details")
            waitText("192.0.2.10", 10_000)
            waitText(a, 5_000)
            shot("details")
            compose.onAllNodesWithContentDescription("Back")[0].performClick()

            // Try the demo printer, then Stop using it: back to the saved printer.
            compose.runOnIdle { app.printer.useDemoPrinter() }
            compose.waitUntil(60_000) { app.printer.isDemo && app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.more").performClick()
            waitText("Stop using the demo printer", 20_000)
            tapText("Stop using the demo printer")
            compose.waitUntil(20_000) { !app.printer.isDemo && app.printer.settings.value?.serial == a }
            waitText("192.0.2.10", 10_000)
        }
    }
}
