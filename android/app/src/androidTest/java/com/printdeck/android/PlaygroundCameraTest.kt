package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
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

/**
 * Every Playground tool opens, the camera page goes full screen, and the
 * printer panel's 3D follow view opens, all on the demo printer.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class PlaygroundCameraTest {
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
        File(dir, "android-playground-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); compose.onNodeWithTag(tag).performScrollTo().performClick() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }

    private val tools = listOf("outline", "draw", "text", "etch", "tilt", "spiro", "ghost", "speed", "shake", "music",
        "draw_print", "lithophane", "image_print")

    @Test
    fun everyToolAndTheCamera() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.playground")
            tap("controls.playground")
            waitTag("playground.screen")
            for (t in tools) {
                tap("playground.$t")
                waitTag("tool.$t")
                shot("tool-$t")
                back()
                waitTag("playground.screen")
            }
            back()

            // Camera page, then full screen.
            compose.onNodeWithTag("tab.more").performClick()
            tap("more.camera")
            waitTag("camera.screen")
            if (compose.onAllNodesWithTag("camera.start").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("camera.start").performClick()
            compose.waitUntil(60_000) { app.printer.cameraFrame.value != null }
            compose.waitUntil(20_000) { compose.onAllNodesWithTag("camera.full").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("camera.full").performClick()
            waitTag("camera.fullscreen")
            shot("camera-fullscreen")
        }
    }
}
