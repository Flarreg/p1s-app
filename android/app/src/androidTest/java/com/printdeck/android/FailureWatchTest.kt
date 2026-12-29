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
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.JobState
import java.io.File

/**
 * Failure detection's settings and its warning screen: sensitivity, Pause the
 * print on an alert, the Dashboard panel's Settings, a spaghetti alert that
 * pauses the print and "It's fine, resume", then a loose part and Stop the print.
 */
@RunWith(AndroidJUnit4::class)
class FailureWatchTest {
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
        File(dir, "android-watch-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun state() = app.printer.status.value?.state

    @Test
    fun detectionSettingsAndWarning() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Settings › Failure detection: High, and pause on an alert.
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:DETECTION" }
            waitTag("settings.open.DETECTION", 20_000)
            lastText("High").performScrollTo().performClick()
            compose.waitUntil(5_000) { app.prefs.string("pref.watch.sensitivity", "normal") == "high" }
            if (!app.prefs.bool("pref.watch.autoPause", false)) compose.onNodeWithTag("pref.pref.watch.autoPause").performScrollTo().performClick()
            compose.waitUntil(5_000) { app.prefs.bool("pref.watch.autoPause", false) }
            shot("detection-settings")
            compose.runOnIdle { app.openPage.value = null }

            // A print; the Dashboard's panel links to these settings.
            compose.onNodeWithTag("tab.printer").performClick()
            app.printer.startDemoSampleForTest()
            compose.waitUntil(120_000) { state() == JobState.PRINTING }
            // At the demo's quick pace the sample can finish before an alert; real time keeps it going.
            compose.runOnIdle { app.prefs.set("pref.demo.pace", "realTime"); app.printer.applyDemoPace() }
            compose.waitUntil(60_000) { app.printer.watchVerdict.value != null }
            waitTag("watch.panel", 30_000)
            clearNote()
            compose.onNodeWithTag("watch.settings").performScrollTo().performClick()
            waitTag("settings.open.DETECTION", 20_000)
            compose.runOnIdle { app.openPage.value = null }
            compose.onNodeWithTag("tab.printer").performClick()
            waitTag("watch.panel", 20_000)

            // Spaghetti: the print pauses by itself, and It's fine, resume carries on.
            app.printer.trigger(uniffi.p1s_ffi.DemoEvent.SPAGHETTI)
            waitTag("watch.alert", 120_000)
            compose.waitUntil(60_000) { state() == JobState.PAUSED }
            waitText("Print paused: it may be failing", 20_000)
            shot("paused-alert")
            lastText("It's fine, resume").performClick()
            compose.waitUntil(60_000) { state() == JobState.PRINTING }
            repeat(4) {
                if (has("watch.ignore")) compose.onNodeWithTag("watch.ignore").performClick()
                compose.waitForIdle()
                runCatching { compose.waitUntil(8_000) { app.printer.watchAlert.value == null } }
            }

            // A loose part, on a fresh print (this one has its findings ignored):
            // Stop the print asks first, then the job is canceled.
            app.printer.perform("Stop", success = "Print stopped") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            compose.runOnIdle { app.prefs.set("pref.demo.pace", "quick"); app.printer.applyDemoPace() }
            app.printer.startDemoSampleForTest()
            compose.waitUntil(120_000) { state() == JobState.PRINTING }
            compose.runOnIdle { app.prefs.set("pref.demo.pace", "realTime"); app.printer.applyDemoPace() }
            app.printer.trigger(uniffi.p1s_ffi.DemoEvent.PART_LOOSE)
            waitTag("watch.alert", 120_000)
            compose.waitUntil(60_000) { app.printer.watchAlert.value != null }
            shot("loose-part")
            lastText("Stop the print").let { runCatching { it.performScrollTo() }; it.performClick() }
            waitText("Stop this print?", 10_000)
            lastText("Stop print").performClick()
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            compose.waitUntil(20_000) { !has("watch.alert") }
            assertEquals(false, app.printer.status.value?.jobActive)
            compose.runOnIdle { app.prefs.remove(listOf("pref.watch.sensitivity", "pref.watch.autoPause", "pref.demo.pace")) }
        }
    }
}
