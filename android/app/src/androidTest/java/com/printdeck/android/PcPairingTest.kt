package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings › PC server against a real p1s-server on the machine running the
 * emulator (10.0.2.2), with the code its `pair` command printed: a wrong code
 * is refused by the certificate check, the right one pairs, Check again reads
 * the PC, and Unpair forgets it.
 */
@RunWith(AndroidJUnit4::class)
class PcPairingTest {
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
        File(dir, "android-pcpair-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }

    @Test
    fun pairCheckUnpair() {
        val args = InstrumentationRegistry.getArguments()
        val code = args.getString("pcCode") ?: error("The tour passes the pairing code p1s-server printed")
        val address = args.getString("pcAddress") ?: "10.0.2.2:8766"
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.runOnIdle { app.pcServer.unpair() }
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:PC_SERVER" }
            waitTag("pc.pair", 20_000)
            clearNote()
            compose.onNodeWithTag("pc.pair").performScrollTo().performClick()
            waitTag("pc.pairDialog", 10_000)
            compose.onNodeWithTag("pc.address").performTextInput(address)

            // A code made for another PC: its certificate doesn't match, so nothing is sent.
            val wrong = code.take(12) + "ZZZZZ-ZZZZZ"
            compose.onNodeWithTag("pc.code").performTextInput(wrong)
            compose.onNodeWithTag("pc.pairGo").performClick()
            waitTag("pc.error", 30_000)
            shot("wrong-code")
            assertNull(app.pcServer.pairing.value)

            // The right code pairs.
            compose.onNodeWithTag("pc.code").performTextClearance()
            compose.onNodeWithTag("pc.code").performTextInput(code)
            compose.onNodeWithTag("pc.pairGo").performClick()
            compose.waitUntil(60_000) { app.pcServer.pairing.value != null }
            waitTag("pc.paired", 20_000)
            waitText("Connected, version", 30_000)
            shot("paired")

            // Check again reads the PC once more.
            clearNote()
            lastText("Check again").performScrollTo().performClick()
            waitText("Connected, version", 30_000)

            // Unpair asks first, then the phone forgets the PC.
            lastText("Unpair").performScrollTo().performClick()
            waitText("Unpair this PC?", 10_000)
            lastText("Unpair").performClick()
            compose.waitUntil(10_000) { app.pcServer.pairing.value == null }
            waitTag("pc.pair", 10_000)
        }
    }
}
