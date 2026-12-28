package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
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
import com.printdeck.android.model.PrinterModel
import com.printdeck.android.ui.settings.SettingsPage
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Controls beyond the basics (jog pad, purge and cold pull helpers, the
 * G-code console and macros) and every Settings page, on the demo printer.
 * Nothing here talks to a real printer or to any website.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class ControlsSettingsTest {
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
        File(dir, "android-controls-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); compose.onNodeWithTag(tag).performScrollTo().performClick() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }

    @Test
    fun controlsExtrasAndEverySettingsPage() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.controls", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.controls").performClick()

            // Jog pad: says to home first, and offers the go-to points.
            tap("controls.jogpad")
            waitTag("jogpad.screen")
            shot("jogpad")
            back()

            // Purge and cold pull helpers.
            tap("controls.helpers")
            waitTag("helpers.screen")
            // Cold nozzle: it offers to heat first; hot: it offers the purge.
            compose.waitUntil(30_000) {
                compose.onAllNodesWithTag("helpers.purge").fetchSemanticsNodes().isNotEmpty() ||
                    compose.onAllNodesWithTag("helpers.heat").fetchSemanticsNodes().isNotEmpty()
            }
            waitTag("coldpull.1")
            shot("helpers")
            back()

            // G-code console: send a harmless command and the printer confirms it.
            tap("gcode.toggle")
            compose.onNodeWithTag("gcode.field").performScrollTo().performTextInput("M400")
            tap("gcode.send")
            compose.waitUntil(30_000) { app.printer.commandStates.value["gcode"] is PrinterModel.CommandState.Confirmed }
            shot("gcode-confirmed")

            // Save it as a macro, run it (asks first), then delete it.
            compose.onNodeWithTag("gcode.field").performScrollTo().performTextInput("M400")
            tap("gcode.saveMacro")
            waitTag("macro.name")
            compose.onNodeWithTag("macro.name").performTextInput("Wait")
            compose.onNodeWithTag("macro.save").performClick()
            waitTag("macro.Wait")
            tap("macro.Wait")
            waitText("Run “Wait”?")
            shot("macro-confirm")
            compose.onAllNodesWithText("Run macro")[0].performClick()
            compose.waitUntil(30_000) { app.printer.commandStates.value["gcode"] is PrinterModel.CommandState.Confirmed }
            clearNote()
            compose.onNodeWithTag("macro.Wait").performScrollTo().performTouchInput { longClick() }
            compose.onAllNodesWithText("Delete")[0].performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("macro.Wait").fetchSemanticsNodes().isEmpty() }

            // Every Settings page opens and shows its settings.
            for (p in SettingsPage.entries) {
                if (p == SettingsPage.PRINTER || p == SettingsPage.EXPLORE) continue
                compose.runOnIdle { app.openPage.value = "settings:${p.name}" }
                waitTag("settings.open.${p.name}", 20_000)
                shot("settings-${p.name.lowercase()}")
                // Back to the Settings list, then back to More, so the next page opens fresh.
                back(); back()
                compose.waitForIdle()
            }
        }
    }
}
