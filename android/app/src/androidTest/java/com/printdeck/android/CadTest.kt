package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.ExperimentalTestApi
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
import com.printdeck.android.model.cad.Kernel
import com.printdeck.android.model.cad.apply
import com.printdeck.android.model.cad.start
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The CAD tab on the emulator: draw a rectangle in a sketch, extrude it into
 * a body, round its edges, check the parameters and interference sheets, and
 * make a drawing sheet of it. Nothing here talks to a printer or a website.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class CadTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(800)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-cad-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitTag(tag: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun tap(tag: String) { compose.onNodeWithTag(tag).performClick() }

    @Test
    fun sketchExtrudeFilletAndDraw() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.screen")
            waitTag("cad.startSketch")
            shot("empty-part")

            // A 40 × 30 rectangle, dragged out on the ground plane.
            tap("cad.startSketch")
            waitTag("sketch.editor")
            compose.waitUntil(10_000) { app.cad.sketch.value != null }
            tap("sketch.tool.rectangle")
            compose.onNodeWithTag("sketch.canvas").performTouchInput {
                swipe(Offset(width * 0.3f, height * 0.62f), Offset(width * 0.7f, height * 0.38f), 600)
            }
            compose.waitUntil(10_000) { (app.cad.sketch.value?.data?.value?.entities?.size ?: 0) >= 4 }
            compose.waitUntil(10_000) { (app.cad.sketch.value?.regions?.size ?: 0) == 1 }
            shot("sketch-rectangle")
            tap("sketch.finish")
            compose.waitUntil(20_000) { app.cad.sketch.value == null && app.cad.scene.value.sketches.isNotEmpty() }

            // Extrude the one closed shape: it is picked by itself.
            tap("cad.tool.extrude")
            waitTag("cad.inspector")
            compose.waitUntil(20_000) { app.cad.scene.value.bodies.size == 1 }
            shot("extrude")
            tap("cad.inspector.ok")
            compose.waitUntil(20_000) { app.cad.edit.value == null && app.cad.scene.value.bodies.size == 1 }
            val volume = app.cad.scene.value.bodies[0].properties?.volume ?: 0.0
            assertTrue("volume $volume", volume > 100)

            // Fillet every edge of the top face by tapping the body's face list.
            app.cad.selection.value = emptyList()
            app.cad.start(com.printdeck.android.model.cad.NewFeature.FILLET)
            waitTag("cad.inspector")
            val body = app.cad.scene.value.bodies[0]
            val top = body.faces.indexOfFirst { it.planar && it.normal.z > 0.9 } + 1
            assertTrue("top face", top > 0)
            compose.runOnIdle { app.cad.apply(com.printdeck.android.model.cad.CadPick.Face(0, top), null) }
            // As on the iPad, the fillet is built once picking ends: OK adds it.
            compose.waitUntil(10_000) { (app.cad.edit.value?.feature?.kind as? com.printdeck.android.model.cad.FeatureKind.Fillet)?.edges?.size == 4 }
            shot("fillet")
            tap("cad.inspector.ok")
            try {
                compose.waitUntil(30_000) { app.cad.edit.value == null && !app.cad.building.value &&
                    (app.cad.scene.value.bodies.firstOrNull()?.properties?.volume ?: volume) < volume - 1 }
            } catch (t: Throwable) {
                shot("fillet-failed")
                throw AssertionError("fillet: errors=${app.cad.scene.value.errors} message=${app.cad.message.value} " +
                    "volume=${app.cad.scene.value.bodies.firstOrNull()?.properties?.volume} before=$volume", t)
            }

            // Parameters and interference sheets.
            tap("cad.partmenu")
            compose.onAllNodesWithText("Parameters")[0].performClick()
            waitTag("cad.parameters")
            tap("parameters.add")
            shot("parameters")
            compose.onAllNodesWithText("Cancel")[0].performClick()

            // A drawing of the part, with the standard views projected.
            tap("cad.partmenu")
            compose.onAllNodesWithText("Drawings")[0].performClick()
            compose.onAllNodesWithText("New drawing")[0].performClick()
            waitTag("drawing.screen")
            compose.waitUntil(60_000) { app.cad.doc.value.drawingList.firstOrNull()?.views?.size == 4 }
            Thread.sleep(3000)
            shot("drawing")
            tap("drawing.add")
            compose.onAllNodesWithText("Overall dimensions")[0].performClick()
            compose.waitUntil(20_000) { (app.cad.doc.value.drawingList.firstOrNull()?.dimensions?.size ?: 0) >= 6 }
            shot("drawing-dimensions")
            tap("drawing.done")
            waitTag("cad.screen")
            shot("part")
        }
    }
}
