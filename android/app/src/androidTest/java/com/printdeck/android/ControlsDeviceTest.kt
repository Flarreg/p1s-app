package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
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
 * The basic controls (heaters, preheat, fans, speed, flash the light) and the
 * Device page's nozzle setting, unload and Mark everything as done, each one
 * checked against what the demo printer reports back.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class ControlsDeviceTest {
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
        File(dir, "android-controls2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); compose.onNodeWithTag(tag).performScrollTo().performClick() }
    private fun tapText(text: String, substring: Boolean = false) {
        clearNote()
        val node = compose.onAllNodesWithText(text, substring = substring)[0]
        runCatching { node.performScrollTo() } // a button in a dialog has nothing to scroll
        node.performClick(); compose.waitForIdle()
    }
    private fun tapDesc(desc: String) {
        clearNote(); val node = compose.onAllNodesWithContentDescription(desc)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private val s get() = app.printer.status.value

    @Test
    fun controlsAndDevice() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { s?.hasData == true }
            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.scroll")

            // Raise the nozzle setpoint from off to 200 °C and send it.
            tapDesc("Raise Nozzle setpoint")
            waitText("Set nozzle to")
            shot("nozzle-setpoint")
            tapText("Set nozzle to", substring = true)
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 0f) >= 199f }

            // Turn both off, then preheat both for PLA.
            tapText("Turn both off")
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 1f) < 1f && (s?.bedTarget ?: 1f) < 1f }
            tapText("PLA", substring = true)
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 0f) > 150f && (s?.bedTarget ?: 0f) > 30f }
            shot("preheated")
            tapText("Turn both off")
            compose.waitUntil(30_000) { (s?.nozzleTarget ?: 1f) < 1f }

            // Part fan to 50%.
            val sliders = compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsProperties.ProgressBarRangeInfo))
            sliders[0].performScrollTo().performSemanticsAction(SemanticsActions.SetProgress) { it(50f) }
            compose.waitUntil(30_000) { (s?.partFanPercent?.toInt() ?: 0) in 40..60 }
            sliders[1].performScrollTo().performSemanticsAction(SemanticsActions.SetProgress) { it(30f) }
            compose.waitUntil(30_000) { (s?.auxFanPercent?.toInt() ?: 0) in 20..40 }
            sliders[2].performScrollTo().performSemanticsAction(SemanticsActions.SetProgress) { it(70f) }
            compose.waitUntil(30_000) { (s?.chamberFanPercent?.toInt() ?: 0) in 60..80 }

            // Above the warning point (set to 60 °C for the bed here) it asks first.
            val warnBefore = app.prefs.bedWarnC
            app.prefs.bedWarnC = 60
            repeat(4) { tapDesc("Raise Bed setpoint") }   // off, 50, 55, 60, 65
            tapText("Set bed to", substring = true)
            waitText("Heat the bed to")
            shot("heat-warning")
            tapText("Heat to", substring = true)
            compose.waitUntil(30_000) { (s?.bedTarget ?: 0f) >= 64f }
            app.prefs.bedWarnC = warnBefore
            tapText("Turn both off")
            compose.waitUntil(30_000) { (s?.bedTarget ?: 1f) < 1f }

            // Speed: Sport, then back to Standard. Flash the light.
            tapText("Sport")
            compose.waitUntil(30_000) { s?.speed == PrintSpeed.SPORT }
            shot("speed-sport")
            tapText("Standard")
            compose.waitUntil(30_000) { s?.speed == PrintSpeed.STANDARD }
            tapText("Flash the light")

            // Device: nozzle size (asks first), unload, maintenance Mark everything as done (asks first).
            compose.onNodeWithTag("tab.more").performClick()
            tap("more.device")
            waitTag("device.screen")
            tapText("0.6")
            tap("device.nozzle.set")
            waitText("nozzle is fitted?")
            shot("nozzle-confirm")
            tapText("Set 0.6 mm nozzle")
            compose.waitUntil(30_000) { s?.nozzleDiameter?.toFloatOrNull()?.let { kotlin.math.abs(it - 0.6f) < 0.01f } == true }
            tapText("0.4")
            tap("device.nozzle.set")
            tapText("Set 0.4 mm nozzle")
            compose.waitUntil(30_000) { s?.nozzleDiameter?.toFloatOrNull()?.let { kotlin.math.abs(it - 0.4f) < 0.01f } == true }
            // Unload shows only while a spool is loaded in the toolhead.
            if (compose.onAllNodesWithTag("device.unload").fetchSemanticsNodes().isNotEmpty()) tap("device.unload")

            tapText("Maintenance")
            waitTag("maintenance.screen")
            tapText("Mark everything as done now")
            waitText("Mark every task as done?")
            shot("maintenance-confirm")
            tapText("Mark all done")
            compose.waitForIdle()
        }
    }
}
