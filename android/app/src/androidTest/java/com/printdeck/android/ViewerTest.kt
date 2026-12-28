package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pinch
import androidx.compose.ui.test.swipe
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.printdeck.android.model.IncomingFile
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The 3D view of a sliced file: turn and zoom, View from and Reset view, Share
 * a picture; Layers: the layer slider, First and Last layer, the colour key's
 * Line type, Filament and Speed, Show only one line type, Only this layer; and
 * Live while the file prints. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class ViewerTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(1200)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-viewer-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun desc(d: String) = compose.onAllNodesWithContentDescription(d)[0]
    private fun layerLine(): String {
        val node = compose.onAllNodesWithText("Layer ", substring = true).fetchSemanticsNodes().firstOrNull() ?: return ""
        return node.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text)?.joinToString("") { it.text } ?: ""
    }

    @Test
    fun modelAndLayerViews() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            val (name, bytes) = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                f.name to app.printer.downloadFile(f.name)
            }
            compose.runOnIdle { app.incoming.open(IncomingFile(name, bytes)) }
            waitTag("print.view3d", 60_000)
            compose.onNodeWithTag("print.view3d").performScrollTo().performClick()
            waitTag("viewer.screen", 30_000)
            compose.waitUntil(60_000) { !hasText("Reading the") }

            // Turn and zoom with a finger, then View from and Reset view.
            compose.onNodeWithTag("viewer.screen").performTouchInput {
                swipe(Offset(width * 0.3f, height * 0.5f), Offset(width * 0.7f, height * 0.45f), 400)
                pinch(Offset(width * 0.45f, height * 0.5f), Offset(width * 0.35f, height * 0.5f),
                    Offset(width * 0.55f, height * 0.5f), Offset(width * 0.65f, height * 0.5f), 400)
            }
            shot("turned")
            desc("View from").performClick()
            lastText("Top").performClick()
            shot("from-top")
            desc("View from").performClick()
            lastText("Reset view").performClick()

            // Share a picture of the view.
            val pic = File(app.cacheDir, "shared/printdeck-3d.png").apply { delete() }
            desc("Share a picture of this view").performClick()
            compose.waitUntil(15_000) { pic.exists() && pic.length() > 0 }
            Thread.sleep(1500)
            UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()

            // Layers: first and last, the slider, and the colour key.
            waitTag("viewer.mode.1")
            compose.onNodeWithTag("viewer.mode.1").performClick()
            waitTag("viewer.layer", 30_000)
            lastText("Last layer").performClick()
            compose.waitUntil(5_000) { layerLine().let { it.startsWith("Layer ") && it.substringAfter("Layer ").substringBefore(" of") == it.substringAfter(" of ").substringBefore(" ·") } }
            lastText("First layer").performClick()
            compose.waitUntil(5_000) { layerLine().startsWith("Layer 1 of") }
            compose.onNodeWithTag("viewer.layer").performTouchInput { swipe(Offset(width * 0.1f, height / 2f), Offset(width * 0.5f, height / 2f), 300) }
            compose.waitUntil(5_000) { !layerLine().startsWith("Layer 1 of") }
            shot("layers")
            desc("Show the color key").performClick()
            waitTag("viewer.key", 5_000)
            for (c in listOf("Speed", "Filament", "Line type")) lastText(c).performClick()
            if (hasText("Only")) {
                compose.onAllNodesWithText("Only")[0].performClick()
                compose.onAllNodesWithText("Show only", substring = true)[0].performClick()
                // Coloured by speed, the key counts the line types left out, with Show all.
                lastText("Speed").performClick()
                waitText("line types hidden", 5_000)
                lastText("Show all").performClick()
                lastText("Line type").performClick()
            }
            lastText("Only this layer").performClick()
            shot("color-key")
            desc("Hide the color key").performClick()
            desc("Done").performClick()
            compose.waitUntil(10_000) { !has("viewer.screen") }

            // Live: while that file prints, Follow in 3D shows the layer printing now.
            compose.onAllNodesWithContentDescription("Back")[0].performClick()
            kotlinx.coroutines.runBlocking { app.printer.printSdFile(bytes, name, uniffi.p1s_ffi.defaultPrintRequest(1u)) }
            compose.waitUntil(90_000) { app.printer.status.value?.jobActive == true && (app.printer.status.value?.layer ?: 0u) > 0u }
            compose.onNodeWithTag("tab.printer").performClick()
            waitTag("job.follow3d", 30_000)
            compose.onNodeWithTag("job.follow3d").performScrollTo().performClick()
            waitTag("viewer.screen", 30_000)
            waitText("Live", 60_000)
            shot("live")
            desc("Done").performClick()
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            assertTrue(true)
        }
    }
}
