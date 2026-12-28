package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Playground › Draw on the bed: draw, Undo stroke, Clear and Undo clear; it
 * stays off until homing and while a print is loaded; Trace it asks first,
 * runs, and Stop ends it. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class PlaygroundDrawTest {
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
        File(dir, "android-draw-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun tapText(text: String) { clearNote(); val node = compose.onAllNodesWithText(text)[0]; runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun stroke(fromX: Float, fromY: Float, toX: Float, toY: Float) {
        compose.onNodeWithTag("draw.bed").performScrollTo().performTouchInput {
            swipe(Offset(width * fromX, height * fromY), Offset(width * toX, height * toY), durationMillis = 600)
        }
        compose.waitForIdle()
    }
    private fun points(): Int {
        val t = compose.onAllNodesWithText(" points", substring = true).fetchSemanticsNodes().firstOrNull() ?: return 0
        val text = t.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text)?.joinToString("") { it.text } ?: return 0
        return text.substringBefore(" points").trim().toIntOrNull() ?: 0
    }

    @Test
    fun drawUndoClearAndTrace() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.playground")
            tap("controls.playground")
            waitTag("playground.screen")
            tap("playground.draw")
            waitTag("tool.draw")

            // Draw two strokes, take one back, clear, then undo the clear.
            stroke(0.2f, 0.2f, 0.8f, 0.3f)
            compose.waitUntil(5_000) { points() >= 2 }
            stroke(0.3f, 0.7f, 0.7f, 0.8f)
            val two = points()
            tapText("Undo stroke")
            compose.waitUntil(5_000) { points() in 2 until two + 1 }
            stroke(0.3f, 0.7f, 0.7f, 0.8f)
            tapText("Clear")
            compose.waitUntil(5_000) { points() == 0 }
            tapText("Undo clear")
            compose.waitUntil(5_000) { points() >= 2 }
            shot("drawing")

            // Not homed: Trace stays off, and Home now is offered.
            compose.onNodeWithTag("playground.start").performScrollTo().assertIsNotEnabled()
            assertTrue(hasText("Home the printer first."))
            tap("playground.home")
            compose.waitUntil(90_000) { app.printer.homed.value }
            compose.waitUntil(10_000) { runCatching { compose.onNodeWithTag("playground.start").assertIsEnabled() }.isSuccess }

            // Trace it asks first, runs, and Stop ends it.
            tap("playground.start")
            waitText("Keep hands out of the printer", 5_000)
            val starts = compose.onAllNodesWithText("Start")
            starts[starts.fetchSemanticsNodes().size - 1].performClick()
            waitTag("playground.stop", 20_000)
            shot("tracing")
            tap("playground.stop")
            compose.waitUntil(30_000) { !has("playground.stop") }

            // While a print is loaded, the Playground is off.
            app.printer.startDemoSampleForTest()
            compose.waitUntil(90_000) { app.printer.status.value?.jobActive == true }
            waitText("Off while a print is loaded.", 20_000)
            compose.onNodeWithTag("playground.start").performScrollTo().assertIsNotEnabled()
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
        }
    }
}
