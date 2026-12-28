package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Reports the demo printer can't make, laid on its status: a firmware update
 * in progress (the note with its percentage), and a roll on the external
 * spool holder (in the Filament panel and on the Device page).
 */
@RunWith(AndroidJUnit4::class)
class StatusExtrasTest {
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
        File(dir, "android-extras-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }

    @Test
    fun firmwareNoteAndExternalSpool() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.ams?.firstOrNull()?.trays?.isNotEmpty() == true }

            // A firmware update at 42%.
            app.printer.statusForTest = { s -> s.copy(firmwareUpdating = true, firmwareProgress = 42u.toUByte()) }
            waitText("The printer is updating its firmware, 42% done", 30_000)
            shot("firmware-update")
            app.printer.statusForTest = null
            compose.waitUntil(30_000) { !hasText("updating its firmware") }

            // A roll on the external spool holder: the first AMS roll's details, on slot 254.
            val roll = app.printer.status.value!!.ams.first().trays.first { it.loaded }
            app.printer.statusForTest = { s -> s.copy(externalSpool = roll.copy(index = 254u)) }
            waitText("External spool", 30_000)
            shot("external-spool")
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "device" }
            waitTag("device.screen", 20_000)
            waitText("External spool", 20_000)
            shot("device-external-spool")
            app.printer.statusForTest = null
        }
    }
}
