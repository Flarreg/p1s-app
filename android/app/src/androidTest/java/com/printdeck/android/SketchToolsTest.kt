package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.cad.CadPick
import com.printdeck.android.model.cad.SketchEntity
import com.printdeck.android.model.cad.SketchTool
import com.printdeck.android.model.cad.V2
import org.junit.Assert.assertEquals
import com.printdeck.android.model.cad.Kernel
import com.printdeck.android.model.cad.NewFeature
import com.printdeck.android.model.cad.apply
import com.printdeck.android.model.cad.start
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The sketch editor's tools, driven as taps on the sketch would: line, circle,
 * three-point arc, polygon and slot; a Vertical constraint; a length dimension
 * set to 25 mm; construction geometry; a linear pattern; then Finish sketch.
 */
@RunWith(AndroidJUnit4::class)
class SketchToolsTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val store get() = app.cad
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-sketch-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun tap(tag: String) { compose.onNodeWithTag(tag).performClick(); compose.waitForIdle() }
    private fun volume() = store.scene.value.bodies.sumOf { it.properties?.volume ?: 0.0 }
    private fun topFace() = store.scene.value.bodies[0].faces.indexOfFirst { it.planar && it.normal.z > 0.9 } + 1

    @Test
    fun sketchTools() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.startSketch")
            tap("cad.startSketch")
            waitTag("sketch.editor")
            compose.waitUntil(10_000) { store.sketch.value != null }
            val m = store.sketch.value!!
            val tol = 0.5
            fun ents() = m.data.value.entities
            fun count(k: SketchEntity.Kind) = ents().count { it.kind == k }
            fun on(block: () -> Unit) { compose.runOnIdle(block); compose.waitForIdle() }

            // Line, circle, three-point arc, polygon, slot.
            on { m.tool = SketchTool.LINE; m.place(V2(-40.0, -30.0), tol); m.place(V2(-10.0, -30.0), tol); m.cancelDraft() }
            assertEquals(1, count(SketchEntity.Kind.LINE))
            on { m.tool = SketchTool.CIRCLE; m.place(V2(20.0, 20.0), tol); m.place(V2(28.0, 20.0), tol) }
            assertEquals(1, count(SketchEntity.Kind.CIRCLE))
            on { m.tool = SketchTool.ARC3; m.place(V2(-30.0, 10.0), tol); m.place(V2(-20.0, 20.0), tol); m.place(V2(-10.0, 10.0), tol) }
            assertEquals(1, count(SketchEntity.Kind.ARC))
            val lines = count(SketchEntity.Kind.LINE)
            on { m.tool = SketchTool.POLYGON; m.place(V2(20.0, -20.0), tol); m.place(V2(28.0, -20.0), tol) }
            assertTrue("a polygon adds its sides", count(SketchEntity.Kind.LINE) >= lines + 5)
            val arcs = count(SketchEntity.Kind.ARC)
            on { m.tool = SketchTool.SLOT; m.place(V2(-45.0, 40.0), tol); m.place(V2(-25.0, 40.0), tol); m.place(V2(-25.0, 44.0), tol) }
            assertTrue("a slot adds two round ends", count(SketchEntity.Kind.ARC) >= arcs + 2)
            shot("shapes")

            // A slanted line made Vertical.
            on { m.tool = SketchTool.LINE; m.place(V2(0.0, -45.0), tol); m.place(V2(6.0, -35.0), tol); m.cancelDraft() }
            val slanted = ents().indexOfLast { it.kind == SketchEntity.Kind.LINE }
            val constraints = m.data.value.constraints.size
            on { m.tool = SketchTool.VERTICAL; m.pick(V2(3.0, -40.0), tol) }
            compose.waitUntil(5_000) { m.data.value.constraints.size > constraints }
            val e = ents()[slanted]
            compose.waitUntil(5_000) { Math.abs((m.point(ents()[slanted].a)?.x ?: 0.0) - (m.point(ents()[slanted].b)?.x ?: 1.0)) < 1e-3 }

            // A length dimension on the first line, set to 25 mm.
            val before = m.data.value.constraints.size
            on { m.tool = SketchTool.DIMENSION; m.pick(V2(-25.0, -30.0), tol) }
            compose.waitUntil(5_000) { m.pendingLength != null || m.data.value.constraints.size > before }
            on { m.commitPendingDimension() }
            compose.waitUntil(5_000) { m.data.value.constraints.size > before }
            val dim = m.data.value.constraints.indexOfLast { it.kind.isDimension }
            assertTrue("a dimension was added", dim >= 0)
            on { m.setDimension(dim, 25.0) }
            val first = ents().indexOfFirst { it.kind == SketchEntity.Kind.LINE }
            compose.waitUntil(5_000) {
                val a = m.point(ents()[first].a); val b = m.point(ents()[first].b)
                a != null && b != null && Math.abs((a - b).length - 25.0) < 1e-3
            }
            shot("dimension")

            // Construction geometry: the first line stops being part of a shape.
            on { m.tool = SketchTool.SELECT; m.select(V2(-25.0, -30.0), tol, false) }
            assertTrue(m.selection.isNotEmpty())
            on { m.toggleConstruction() }
            compose.waitUntil(5_000) { ents().any { it.construction } }

            // A linear pattern of the circle: three in a row.
            val circle = ents().first { it.kind == SketchEntity.Kind.CIRCLE }
            val c = m.point(circle.center)!!; val r = circle.radius ?: 0.0
            on { m.selection = setOf(com.printdeck.android.model.cad.SketchItem.Entity(ents().indexOf(circle))) }
            assertTrue("circle at $c r $r", r > 0)
            val circles = count(SketchEntity.Kind.CIRCLE)
            on { m.patternLinear(3, V2(0.0, r * 3)) }
            compose.waitUntil(5_000) { count(SketchEntity.Kind.CIRCLE) == circles + 2 }
            shot("pattern")
            assertTrue(e.kind == SketchEntity.Kind.LINE)

            // Finish sketch keeps it in the part.
            tap("sketch.finish")
            compose.waitUntil(20_000) { store.sketch.value == null && store.scene.value.sketches.isNotEmpty() }
        }
    }
}
