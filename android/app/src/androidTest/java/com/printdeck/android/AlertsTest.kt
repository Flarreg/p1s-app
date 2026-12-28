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
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Banners and alerts: the sample banner and error, Show banners for,
 * Confirmations, and a serious alert (SD card out) on the Printer tab with
 * its fix steps, which goes away when the card is back.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class AlertsTest {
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
        File(dir, "android-alerts-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun tapText(text: String) {
        val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun openSettings(page: String) {
        compose.onNodeWithTag("tab.more").performClick()
        compose.runOnIdle { app.openPage.value = "settings:$page" }
        waitTag("settings.open.$page", 20_000)
    }

    @Test
    fun bannersAndAlerts() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            openSettings("ALERTS")
            tapText("Show a sample banner")
            compose.waitUntil(5_000) { app.printer.banner.value?.text == "Light on" }
            assertFalse(app.printer.banner.value!!.isError)
            shot("sample-banner")
            tapText("Show a sample error")
            compose.waitUntil(5_000) { app.printer.banner.value?.isError == true }
            shot("sample-error")
            compose.runOnIdle { app.printer.dismissBanner() }

            compose.onAllNodesWithText("Show banners for")[0].performScrollTo().performClick()
            tapText("Long (6 s)")
            assertEquals("long", app.prefs.string("pref.banner.duration", "normal"))
            compose.onAllNodesWithText("Show banners for")[0].performScrollTo().performClick()
            tapText("Normal (3 s)")
            val confirmations = app.prefs.bool("pref.banner.success", true)
            compose.onNodeWithTag("pref.pref.banner.success").performScrollTo().performClick()
            assertEquals(!confirmations, app.prefs.bool("pref.banner.success", true))
            compose.onNodeWithTag("pref.pref.banner.success").performScrollTo().performClick()
            back(); back()

            // SD card out: a serious alert on the Printer tab, with how to fix it.
            compose.runOnIdle { app.printer.setDemoConditionForTest(uniffi.p1s_ffi.DemoCondition.NO_SD_CARD, true) }
            compose.onNodeWithTag("tab.printer").performClick()
            waitText("No SD card in the printer")
            tapText("No SD card in the printer")
            waitText("How to fix it")
            val sdAlert = app.alerts.current.value.first { it.id == "sd:missing" }
            if (sdAlert.steps.isNotEmpty()) waitText(sdAlert.steps[0].take(24))
            shot("sd-card-alert")
            assertTrue(app.alerts.current.value.any { it.id == "sd:missing" })
            compose.runOnIdle { app.printer.setDemoConditionForTest(uniffi.p1s_ffi.DemoCondition.NO_SD_CARD, false) }
            compose.waitUntil(30_000) { app.alerts.current.value.none { it.id == "sd:missing" } }
            compose.waitUntil(10_000) { !hasText("No SD card in the printer") }
        }
    }
}
