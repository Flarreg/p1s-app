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
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket

/**
 * A camera that takes the connection but sends no picture: after 8 seconds
 * the camera page says why the first picture may not come, with Try again.
 * The silent camera is a socket on 127.0.0.1 in this test.
 */
@RunWith(AndroidJUnit4::class)
class CameraSlowTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()

    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }

    @Test
    fun slowFirstPicture() {
        // Accepts and holds every connection, and never answers.
        val silent = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val held = mutableListOf<Socket>()
        val acceptor = Thread { runCatching { while (true) held += silent.accept() } }.apply { isDaemon = true; start() }
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
                waitTag("light.switch", 60_000)
                compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
                val good = app.printer.settings.value!!
                assertTrue(uniffi.p1s_ffi.isDemoPrinter(good.serial) && good.host == "127.0.0.1")
                compose.runOnIdle { app.printer.connect(good.copy(cameraPort = silent.localPort.toUShort())) }
                compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
                compose.onNodeWithTag("tab.more").performClick()
                compose.runOnIdle { app.openPage.value = "camera" }
                waitTag("camera.screen", 20_000)
                if (has("camera.start")) compose.onNodeWithTag("camera.start").performClick()
                compose.waitUntil(12_000) { hasText("Still waiting for the first picture") }
                assertTrue(hasText("Try again"))
                val bmp: Bitmap? = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
                bmp?.let { b -> File(File(app.filesDir, "shots").apply { mkdirs() }, "android-camslow-dark-01-waiting.png").outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) } }
                compose.runOnIdle { app.printer.connect(good) }
            }
        } finally {
            runCatching { silent.close() }; held.forEach { runCatching { it.close() } }; acceptor.interrupt()
        }
    }
}
