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
import uniffi.p1s_ffi.AlertLevel
import uniffi.p1s_ffi.JobState
import java.io.File

/**
 * Settings › Demo printer: Try the alerts (a printer condition and a
 * maintenance alert at a chosen level, then Clear everything) and an event row
 * (Finish the print now) on a running demo print.
 */
@RunWith(AndroidJUnit4::class)
class DemoPageTest {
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
        File(dir, "android-demopage-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun alerts() = app.alerts.current.value

    @Test
    fun tryTheAlertsAndEvents() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:DEMO" }
            waitTag("settings.open.DEMO", 20_000)

            // Try the alerts: AMS wet is a serious alert from the printer's status.
            clearNote()
            lastText("Try the alerts").performScrollTo().performClick()
            waitTag("demo.alerts", 10_000)
            compose.onNodeWithTag("demo.condition.AMS_WET").performClick()
            compose.waitUntil(30_000) { alerts().any { it.id.endsWith(":humidity") && it.level == AlertLevel.SERIOUS } }

            // A maintenance alert forced to Minor, without touching the log.
            val item = app.maintenance.items.value.first()
            runCatching { lastText(item.title).performScrollTo() }
            lastText(item.title).performClick()
            lastText("Minor").performClick()
            compose.waitUntil(10_000) { alerts().any { it.id == "maint:${item.id}" && it.level == AlertLevel.MINOR } }
            shot("try-the-alerts")

            // Clear everything takes both away.
            runCatching { lastText("Clear everything").performScrollTo() }
            lastText("Clear everything").performClick()
            compose.waitUntil(30_000) { alerts().none { it.id.endsWith(":humidity") || it.id == "maint:${item.id}" } }
            lastText("Done").performClick()
            compose.waitUntil(5_000) { !has("demo.alerts") }

            // An event row on a running print: Finish the print now.
            app.printer.startDemoSampleForTest()
            compose.waitUntil(90_000) { app.printer.status.value?.state == JobState.PRINTING }
            clearNote()
            lastText("Finish the print now").performScrollTo().performClick()
            compose.waitUntil(60_000) { app.printer.status.value?.state == JobState.FINISHED }
            assertTrue(app.printer.status.value?.jobActive == false)
        }
    }
}
