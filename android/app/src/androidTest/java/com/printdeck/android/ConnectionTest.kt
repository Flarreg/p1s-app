package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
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
import uniffi.p1s_ffi.ConnectionState
import java.io.File

/**
 * The connection strip's states against the demo printer on this phone: a wrong
 * access code, a changed certificate (Trust it again), reconnecting while the
 * saved report shows, and not connected. Nothing leaves 127.0.0.1.
 */
@RunWith(AndroidJUnit4::class)
class ConnectionTest {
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
        File(dir, "android-connection-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun tapText(text: String) {
        compose.runOnIdle { app.printer.dismissBanner() }
        val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }
        node.performClick(); compose.waitForIdle()
    }
    private fun conn() = app.printer.connection.value

    @Test
    fun connectionStates() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true && conn() is ConnectionState.Connected }
            val good = app.printer.settings.value!!
            assertTrue("demo printer only", uniffi.p1s_ffi.isDemoPrinter(good.serial) && good.host == "127.0.0.1")
            shot("connected")

            // Save the report so the next connection shows it while it waits.
            compose.runOnIdle { app.printer.saveStatusCache(force = true) }
            val cache = File(app.filesDir, "status-demo.bin")
            compose.waitUntil(10_000) { cache.exists() && cache.length() > 0 }

            // Wrong access code: the saved report, the strip says why and offers to change it.
            val saved = uniffi.p1s_ffi.statusFromCache(cache.readBytes())
            assertTrue("the saved report reads back with data: $saved", saved?.hasData == true)
            compose.runOnIdle { app.printer.connect(good.copy(accessCode = "99999999")) }
            assertTrue("the saved report shows at once: cached=${app.printer.statusIsCached.value} data=${app.printer.status.value?.hasData}",
                app.printer.statusIsCached.value && app.printer.status.value?.hasData == true)
            compose.waitUntil(30_000) { conn() is ConnectionState.WrongAccessCode }
            waitText("Wrong access code", 10_000)
            assertTrue("still the saved report: cached=${app.printer.statusIsCached.value} data=${app.printer.status.value?.hasData}",
                app.printer.statusIsCached.value && app.printer.status.value?.hasData == true)
            waitText("Change the access code", 10_000)
            assertTrue(hasText("Showing the last report saved on this phone"))
            shot("wrong-code")

            // Changed certificate: Trust it again asks first, then connects.
            compose.runOnIdle { app.printer.connect(good.copy(certFingerprint = "00".repeat(32))) }
            compose.waitUntil(30_000) { conn() is ConnectionState.CertificateChanged }
            waitText("Printer identity changed", 10_000)
            shot("certificate")
            tapText("Trust the printer again…")
            waitText("Trust the new certificate?", 10_000)
            tapText("Trust it")
            compose.waitUntil(60_000) { conn() is ConnectionState.Connected }

            // Reconnecting: nothing answers on that port, so it keeps trying with the saved report shown.
            compose.runOnIdle { app.printer.saveStatusCache(force = true) }
            compose.runOnIdle { app.printer.connect(good.copy(mqttPort = 9u.toUShort())) }
            compose.waitUntil(60_000) { conn() is ConnectionState.Reconnecting }
            waitText("Reconnecting", 30_000)
            shot("reconnecting")

            // Not connected: the waiting view offers Try again, which connects again.
            compose.runOnIdle { app.printer.connect(good); app.printer.disconnect() }
            compose.waitUntil(10_000) { conn() is ConnectionState.Closed }
            waitText("Not connected", 10_000)
            waitText("Try again", 10_000)
            shot("closed")
            tapText("Try again")
            compose.waitUntil(60_000) { conn() is ConnectionState.Connected && app.printer.status.value?.hasData == true }
            waitTag("light.switch", 30_000)
        }
    }
}
