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

/**
 * The 3D model preview of a saved model that's too big for the printer: its
 * size, and the "Bigger than the 256 mm build volume" warning.
 */
@RunWith(AndroidJUnit4::class)
class ModelPreviewTest {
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
        File(dir, "android-preview-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }

    /** A closed box as an ASCII STL, [x] by [y] by [z] mm. */
    private fun box(x: Double, y: Double, z: Double): ByteArray {
        val v = listOf(0.0 to 0.0, x to 0.0, x to y, 0.0 to y)
        val sb = StringBuilder("solid box\n")
        fun tri(a: Triple<Double, Double, Double>, b: Triple<Double, Double, Double>, c: Triple<Double, Double, Double>) {
            sb.append(" facet normal 0 0 0\n  outer loop\n")
            for (p in listOf(a, b, c)) sb.append("   vertex ${p.first} ${p.second} ${p.third}\n")
            sb.append("  endloop\n endfacet\n")
        }
        fun p(i: Int, h: Double) = Triple(v[i].first, v[i].second, h)
        tri(p(0, 0.0), p(2, 0.0), p(1, 0.0)); tri(p(0, 0.0), p(3, 0.0), p(2, 0.0))   // bottom
        tri(p(0, z), p(1, z), p(2, z)); tri(p(0, z), p(2, z), p(3, z))               // top
        for (i in 0 until 4) {
            val j = (i + 1) % 4
            tri(p(i, 0.0), p(j, 0.0), p(j, z)); tri(p(i, 0.0), p(j, z), p(i, z))
        }
        sb.append("endsolid box\n")
        return sb.toString().toByteArray()
    }

    @Test
    fun overSizeWarning() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            app.explore.importAndPrint(box(300.0, 40.0, 10.0), "wide-box.stl", null, print = false)
            fun wide(n: String) = n.lowercase().replace('-', ' ').replace('_', ' ').contains("wide box")
            compose.waitUntil(60_000) { app.library.models.value.any { wide(it.name) } }
            val m = app.library.models.value.first { wide(it.name) }
            compose.onNodeWithTag("tab.models").performClick()
            waitTag("model.${m.name}", 20_000)
            clearNote()
            compose.onNodeWithTag("model.${m.name}").performScrollTo().performClick()
            waitTag("model.detail", 10_000)
            compose.onNodeWithTag("detail.view3d").performClick()
            waitTag("viewer.screen", 30_000)
            waitText("300.0 × 40.0 × 10.0 mm", 30_000)
            waitText("Bigger than the 256 mm build volume", 5_000)
            shot("over-size")
        }
    }
}
