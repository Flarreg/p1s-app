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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.AlertLevel
import java.io.File

/**
 * Maintenance due levels: coming up (minor), due (serious), and far overdue
 * (critical, which holds printing behind three confirmations), shown in
 * Maintenance and as alerts; Mark as done clears it. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class MaintenanceTest {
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
        File(dir, "android-maintenance-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }

    @Test
    fun dueLevelsAndTheGate() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            val store = app.maintenance
            compose.runOnIdle { store.reset() }
            // The longest job, so no other job crosses a level first.
            val item = store.items.value.maxBy { it.intervalHours }
            val id = "maint:${item.id}"
            fun level() = app.alerts.current.value.firstOrNull { it.id == id }?.level
            val base0 = store.baseHours.value
            fun setLeft(hours: Double) = compose.runOnIdle { store.setBaseHours(base0 + item.intervalHours - hours) }

            // Coming up: 10 print hours left.
            setLeft(10.0)
            compose.waitUntil(20_000) { level() == AlertLevel.MINOR }
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "maintenance" }
            waitTag("maintenance.screen", 20_000)
            compose.onNodeWithTag("maintenance.${item.id}").performScrollTo()
            waitText("10 h", 10_000)
            shot("coming-up")

            // Due: just past its interval.
            setLeft(-1.0)
            compose.waitUntil(20_000) { level() == AlertLevel.SERIOUS }
            compose.onNodeWithTag("maintenance.${item.id}").performScrollTo()
            assertTrue(hasText("Due"))
            shot("due")

            // A whole interval late: critical, and printing takes three steps.
            setLeft(-item.intervalHours - 1)
            compose.waitUntil(20_000) { level() == AlertLevel.CRITICAL }
            // A new critical problem pops up full screen first, as on the iPad.
            waitTag("critical.close", 20_000)
            shot("critical-popup")
            compose.onNodeWithTag("critical.close").also { runCatching { it.performScrollTo() } }.performClick()
            compose.waitUntil(10_000) { !has("critical.close") }
            val ask = CoroutineScope(Dispatchers.Main).async { app.alerts.clearToPrint() }
            waitTag("gate.critical", 20_000)
            assertTrue(app.alerts.gate.value?.critical == true)
            assertTrue(app.alerts.gate.value!!.alerts.any { it.id == id })
            shot("gate")
            compose.onAllNodesWithText("Don't print")[0].performClick()
            compose.waitUntil(10_000) { ask.isCompleted }
            assertFalse(kotlinx.coroutines.runBlocking { ask.await() })

            // Mark as done clears it.
            clearNote()
            compose.onNodeWithTag("maintenance.${item.id}").performScrollTo().performClick()
            waitTag("maintenance.done.${item.id}", 5_000)
            compose.onNodeWithTag("maintenance.done.${item.id}").performScrollTo().performClick()
            compose.waitUntil(20_000) { level() == null }
            assertEquals(item.intervalHours, store.hoursLeft(store.items.value.first { it.id == item.id }), 0.01)
            compose.runOnIdle { store.setBaseHours(base0); store.reset() }
        }
    }
}
