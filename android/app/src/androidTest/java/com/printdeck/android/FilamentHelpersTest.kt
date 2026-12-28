package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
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
import com.printdeck.android.model.PrinterModel
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Controls › Purge and cold pull: heat, purge 20 mm, the three cold pull steps
 * and Done, then closing with the nozzle hot asks to turn the heater off.
 */
@RunWith(AndroidJUnit4::class)
class FilamentHelpersTest {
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
        File(dir, "android-helpers-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); runCatching { compose.onNodeWithTag(tag).performScrollTo() }; compose.onNodeWithTag(tag).performClick(); compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun target() = app.printer.status.value?.nozzleTarget ?: -1f
    private fun confirmedAt(key: String) = (app.printer.commandStates.value[key] as? PrinterModel.CommandState.Confirmed)?.at ?: 0L

    @Test
    fun purgeAndColdPull() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.helpers", 20_000)
            tap("controls.helpers")
            waitTag("helpers.screen", 10_000)

            // Cold, the purge asks for heat first.
            tap("helpers.heat")
            compose.waitUntil(30_000) { target() == 220f }
            compose.waitUntil(30_000) { confirmedAt("purge") > 0L }
            compose.waitUntil(240_000) { (app.printer.status.value?.nozzleTemp ?: 0f) >= 190f }
            waitTag("helpers.purge", 20_000)
            lastText("20 mm").performClick()
            waitText("Purge 20 mm", 5_000)
            val before = confirmedAt("purge")
            tap("helpers.purge")
            compose.waitUntil(30_000) { confirmedAt("purge") > before }
            shot("purge")

            // Cold pull: heat, push by hand, cool, then Done turns the heater off.
            tap("coldpull.1")
            compose.waitUntil(30_000) { target() == 250f }
            tap("coldpull.2")
            tap("coldpull.3")
            compose.waitUntil(30_000) { target() == 90f }
            compose.waitUntil(10_000) { hasText("Cooling, at") || hasText("Pull the filament out") }
            shot("cold-pull")
            lastText("Done, turn the heater off").performScrollTo().performClick()
            compose.waitUntil(30_000) { target() == 0f }

            // Heated here and left hot: closing asks first.
            tap("coldpull.1")
            compose.waitUntil(30_000) { target() == 250f }
            clearNote()
            compose.onAllNodesWithContentDescription("Back").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
            waitText("Leave the nozzle at", 10_000)
            shot("leave-hot")
            lastText("Turn the heater off").performClick()
            compose.waitUntil(30_000) { target() == 0f }
            compose.waitUntil(10_000) { !has("helpers.screen") }
            assertEquals(0f, target())
        }
    }
}
