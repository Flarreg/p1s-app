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
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The SD card list when it can't be read (with Try again) and when it's empty. */
@RunWith(AndroidJUnit4::class)
class SdStatesTest {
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
        File(dir, "android-sdstates-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun readAgain() { clearNote(); compose.onAllNodesWithText("Read again")[0].performScrollTo().performClick(); compose.waitForIdle() }

    @Test
    fun errorAndEmpty() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.runOnIdle { app.openPage.value = "sdcard" }
            waitText("calibration-cube", 60_000)

            // A listing that fails says why in plain words, with Try again.
            app.printer.sdErrorForTest = "Connection timed out (os error 110)"
            readAgain()
            waitTag("sd.error", 30_000)
            waitText("didn't answer in time", 5_000)
            shot("sd-error")
            app.printer.sdErrorForTest = null
            clearNote()
            compose.onNodeWithTag("sd.retry").performClick()
            waitText("calibration-cube", 30_000)
            compose.waitUntil(5_000) { !has("sd.error") }

            // Empty: every file deleted from the demo printer's card.
            kotlinx.coroutines.runBlocking {
                app.printer.listFiles().filter { !it.isDir }.forEach { app.printer.deleteFile(it.name) }
            }
            readAgain()
            waitTag("sd.empty", 30_000)
            shot("sd-empty")
        }
    }
}
