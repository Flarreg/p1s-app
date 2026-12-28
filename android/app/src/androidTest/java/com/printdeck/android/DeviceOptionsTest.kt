package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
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
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The Device page's switches, each checked against what the demo printer
 * reports back: AMS options, the spaghetti check's pause, timelapse and camera
 * recording; the print options this phone remembers; and loading a slot.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class DeviceOptionsTest {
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
        File(dir, "android-device2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String) {
        clearNote(); val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }
    /** Flip a switch row and wait until the printer reports the new value, then flip it back. */
    private fun flip(title: String, read: () -> Boolean?) {
        val before = read() ?: return
        tapText(title)
        compose.waitUntil(30_000) { read() == !before }
        tapText(title)
        compose.waitUntil(30_000) { read() == before }
    }

    @Test
    fun deviceSwitches() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { s?.hasData == true }
            compose.onNodeWithTag("tab.more").performClick()
            clearNote()
            compose.onNodeWithTag("more.device").performClick()
            waitTag("device.screen")
            waitTag("device.slot.0")

            shot("device")
            tapText("AMS options")   // the AMS switches sit under Show, as on the iPad
            flip("Read new spools when inserted") { s?.amsReadOnInsert }
            flip("Read all spools at power on") { s?.amsReadAtPowerOn }
            flip("Estimate what's left on Bambu spools") { s?.amsEstimateRemaining }
            flip("Record timelapses") { s?.timelapse }
            flip("Camera recording") { s?.cameraRecording }
            if (s?.spaghettiDetection == true) flip("Pause the print when it triggers") { s?.spaghettiPausesPrint }
            shot("device-switches")

            // Spaghetti check sensitivity: High, then back to what it was.
            if (s?.spaghettiDetection != true) {
                tapText("Spaghetti check")
                compose.waitUntil(30_000) { s?.spaghettiDetection == true }
            }
            val sens = s?.spaghettiSensitivity ?: uniffi.p1s_ffi.DetectionSensitivity.MEDIUM
            tapText("High")
            compose.waitUntil(30_000) { s?.spaghettiSensitivity == uniffi.p1s_ffi.DetectionSensitivity.HIGH }
            tapText(sens.name.lowercase().replaceFirstChar { it.uppercase() })
            compose.waitUntil(30_000) { s?.spaghettiSensitivity == sens }

            // Print options: the printer doesn't report them, so the phone remembers what it sent.
            val recovery = app.prefs.bool("pref.device.autoRecovery", true)
            tapText("Recover from step loss")
            compose.waitUntil(10_000) { app.prefs.bool("pref.device.autoRecovery", true) == !recovery }
            tapText("Recover from step loss")
            compose.waitUntil(10_000) { app.prefs.bool("pref.device.autoRecovery", true) == recovery }
            val refill = app.prefs.bool("pref.device.autoRefill", false)
            tapText("Switch to a matching spool when one runs out")
            assertEquals(!refill, app.prefs.bool("pref.device.autoRefill", false))
            tapText("Switch to a matching spool when one runs out")

            // Load slot 2 into the nozzle, from its menu.
            val slot = s?.ams?.firstOrNull()?.trays?.getOrNull(1)
            if (slot != null && slot.loaded && s?.activeTray != slot.index) {
                clearNote()
                compose.onNodeWithTag("device.slot.1").performScrollTo().performClick()
                tapText("Load into the nozzle")
                compose.waitUntil(120_000) { s?.activeTray == slot.index }
                shot("slot-2-loaded")
            }
        }
    }
}
