package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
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
import androidx.test.uiautomator.UiDevice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings › Camera (start when opening, frame rate), the Camera page's Start,
 * chamber light and Share a picture, and a camera that can't be reached
 * showing why with Start camera again. Demo printer only, on 127.0.0.1.
 */
@RunWith(AndroidJUnit4::class)
class CameraTest {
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
        File(dir, "android-camera-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String) { clearNote(); val node = compose.onAllNodesWithText(text)[0]; runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun openCamera() {
        compose.onNodeWithTag("tab.more").performClick()
        compose.runOnIdle { app.openPage.value = "camera" }
        waitTag("camera.screen", 20_000)
    }
    private fun prefs() = app.getSharedPreferences("prefs", 0)

    @Test
    fun cameraSettingsAndPage() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Settings › Camera: don't start on opening, and 5 frames a second.
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:CAMERA" }
            waitTag("settings.open.CAMERA", 20_000)
            compose.onNodeWithTag("pref.pref.camera.autoStart").performScrollTo().performClick()
            compose.waitUntil(5_000) { !prefs().getBoolean("pref.camera.autoStart", true) }
            tapText("Frame rate")
            tapText("5 fps")
            assertEquals("saver", prefs().getString("pref.camera.frameRate", "full"))
            shot("camera-settings")
            back(); back()

            // The Camera page waits for Start, then shows live pictures.
            openCamera()
            waitText("Camera is off", 10_000)
            assertFalse(app.printer.cameraRunning.value)
            shot("camera-off")
            compose.onNodeWithTag("camera.start").performClick()
            compose.waitUntil(60_000) { app.printer.cameraFrame.value != null }
            waitText("LIVE", 10_000)

            // Chamber light from the camera page.
            val light = app.printer.status.value?.chamberLight ?: false
            clearNote()
            compose.onAllNodesWithContentDescription("Chamber light")[0].performClick()
            compose.waitUntil(30_000) { app.printer.status.value?.chamberLight == !light }

            // Share a picture: the picture is saved for the share sheet.
            val shared = File(app.cacheDir, "shared/printer-camera.jpg")
            shared.delete()
            compose.onAllNodesWithContentDescription("Share a picture")[0].performClick()
            compose.waitUntil(10_000) { shared.exists() && shared.length() > 0 }
            Thread.sleep(1500)
            UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()
            back()

            // A camera that doesn't answer: it says so, and Start camera is there again.
            val good = app.printer.settings.value!!
            assertTrue(uniffi.p1s_ffi.isDemoPrinter(good.serial) && good.host == "127.0.0.1")
            compose.runOnIdle { app.printer.connect(good.copy(cameraPort = 9u.toUShort())) }
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            openCamera()
            compose.onNodeWithTag("camera.start").performClick()
            compose.waitUntil(60_000) { app.printer.cameraError.value != null }
            waitTag("camera.start", 10_000)
            shot("camera-error")
            back()

            // Back on the right port, it starts again.
            compose.runOnIdle { app.printer.connect(good) }
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            openCamera()
            compose.onNodeWithTag("camera.start").performClick()
            compose.waitUntil(60_000) { app.printer.cameraFrame.value != null }
            back()
            compose.runOnIdle { prefs().edit().remove("pref.camera.autoStart").remove("pref.camera.frameRate").apply() }
        }
    }
}
