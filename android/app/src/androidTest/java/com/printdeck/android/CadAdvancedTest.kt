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
import com.printdeck.android.model.cad.FeatureKind
import com.printdeck.android.model.cad.PlaneBase
import com.printdeck.android.model.cad.PlaneRef
import com.printdeck.android.model.cad.SketchTool
import com.printdeck.android.model.cad.V2
import com.printdeck.android.model.cad.insidePoint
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
 * CAD on sketches of its own: a construction plane off the block's top, a
 * split of the block down its middle, a revolve of a rectangle away from the
 * axis, a loft between two circles on parallel planes, and the flat pattern
 * DXF of a plate. Each must build without an error.
 */
@RunWith(AndroidJUnit4::class)
class CadAdvancedTest {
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
        File(dir, "android-cad7-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun tap(tag: String) { compose.onNodeWithTag(tag).performClick(); compose.waitForIdle() }
    private fun volume() = store.scene.value.bodies.sumOf { it.properties?.volume ?: 0.0 }
    private fun topFace() = store.scene.value.bodies[0].faces.indexOfFirst { it.planar && it.normal.z > 0.9 } + 1

    private fun block() {
        tap("cad.startSketch")
        waitTag("sketch.editor")
        compose.waitUntil(10_000) { store.sketch.value != null }
        tap("sketch.tool.rectangle")
        compose.onNodeWithTag("sketch.canvas").performTouchInput {
            swipe(Offset(width * 0.3f, height * 0.62f), Offset(width * 0.7f, height * 0.38f), 600)
        }
        compose.waitUntil(10_000) { (store.sketch.value?.regions?.size ?: 0) == 1 }
        tap("sketch.finish")
        compose.waitUntil(20_000) { store.sketch.value == null && store.scene.value.sketches.isNotEmpty() }
        tap("cad.tool.extrude")
        waitTag("cad.inspector")
        compose.waitUntil(20_000) { store.scene.value.bodies.size == 1 }
        tap("cad.inspector.ok")
        compose.waitUntil(20_000) { store.edit.value == null && !store.building.value && store.scene.value.bodies.size == 1 }
    }

    /** Builds [new] from [picks], checks it, then undoes it. */
    private fun feature(new: NewFeature, picks: List<CadPick>, during: List<CadPick> = emptyList(), check: (baseVolume: Double, baseBodies: Int) -> Boolean) {
        val baseVolume = volume(); val baseBodies = store.scene.value.bodies.size; val features = store.doc.value.features.size
        compose.runOnIdle { store.selection.value = picks; store.start(new) }
        waitTag("cad.inspector", 10_000)
        // Picks made while the feature is open, as a finger on the part would.
        during.forEach { p -> compose.runOnIdle { store.apply(p, null) } }
        compose.waitUntil(30_000) { !store.building.value }
        shot(new.name.lowercase())
        tap("cad.inspector.ok")
        try {
            compose.waitUntil(60_000) { store.edit.value == null && !store.building.value && store.doc.value.features.size == features + 1 }
            val last = store.doc.value.features.last()
            assertTrue("${new.title}: ${store.featureError(last.id)}", store.featureError(last.id) == null)
            compose.waitUntil(10_000) { check(baseVolume, baseBodies) }
        } catch (t: Throwable) {
            throw AssertionError("${new.title}: volume ${volume()} (was $baseVolume), bodies ${store.scene.value.bodies.size} (was $baseBodies), " +
                "errors ${store.scene.value.errors}, message ${store.message.value}", t)
        }
        compose.runOnIdle { store.undo() }
        compose.waitUntil(30_000) { store.doc.value.features.size == features && !store.building.value && Math.abs(volume() - baseVolume) < 0.5 }
    }

    private fun on(block: () -> Unit) { compose.runOnIdle(block); compose.waitForIdle() }

    /** A sketch on [plane] holding what [draw] places, finished; returns its id. */
    private fun sketch(plane: PlaneRef, draw: (com.printdeck.android.model.cad.SketchEditorModel) -> Unit): String {
        val before = store.scene.value.sketches.map { it.id }.toSet()
        on { store.newSketch(plane) }
        compose.waitUntil(10_000) { store.sketch.value != null }
        val m = store.sketch.value!!
        on { draw(m) }
        on { store.finishSketch() }
        compose.waitUntil(30_000) { store.sketch.value == null && !store.building.value && store.scene.value.sketches.any { it.id !in before } }
        return store.scene.value.sketches.first { it.id !in before }.id
    }
    private fun region(id: String) = store.scene.value.sketches.first { it.id == id }.regions.first().let { CadPick.Region(id, insidePoint(it)!!) }
    private fun commit(features: Int) {
        compose.waitUntil(30_000) { !store.building.value }
        tap("cad.inspector.ok")
        compose.waitUntil(60_000) { store.edit.value == null && !store.building.value && store.doc.value.features.size == features + 1 }
        val last = store.doc.value.features.last()
        assertTrue("${last.name}: ${store.featureError(last.id)}", store.featureError(last.id) == null)
    }

    @Test
    fun ownSketches() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.startSketch")
            block()

            // A construction plane 10 mm off the top face.
            feature(NewFeature.PLANE, listOf(CadPick.Face(0, topFace()))) { _, _ -> store.scene.value.datums.isNotEmpty() }

            // Split the block down the middle of its width.
            val p = store.scene.value.bodies[0].properties!!
            val mid = (p.min.x + p.max.x) / 2
            var features = store.doc.value.features.size
            on { store.selection.value = listOf(CadPick.Body(0)); store.start(NewFeature.SPLIT) }
            waitTag("cad.inspector", 10_000)
            on { store.updateKind { k -> (k as FeatureKind.Split).copy(body = 0, plane = PlaneRef(PlaneBase.YZ, mid)) } }
            commit(features)
            compose.waitUntil(20_000) { store.scene.value.bodies.size == 2 }
            shot("split")
            on { store.undo() }
            compose.waitUntil(30_000) { !store.building.value && store.scene.value.bodies.size == 1 }

            // Revolve a rectangle that sits beside the axis: a ring.
            val ringSketch = sketch(PlaneRef(PlaneBase.XZ)) { m ->
                m.tool = SketchTool.RECTANGLE; m.place(V2(60.0, 0.0), 0.5); m.place(V2(70.0, 10.0), 0.5)
            }
            features = store.doc.value.features.size
            var bodies = store.scene.value.bodies.size
            on { store.selection.value = listOf(region(ringSketch)); store.start(NewFeature.REVOLVE) }
            waitTag("cad.inspector", 10_000)
            commit(features)
            compose.waitUntil(20_000) { store.scene.value.bodies.size > bodies }
            shot("revolve")

            // Loft between a circle on the ground and one 30 mm up.
            val low = sketch(PlaneRef(PlaneBase.XY, -60.0)) { m -> m.tool = SketchTool.CIRCLE; m.place(V2(-80.0, -80.0), 0.5); m.place(V2(-70.0, -80.0), 0.5) }
            val high = sketch(PlaneRef(PlaneBase.XY, -30.0)) { m -> m.tool = SketchTool.CIRCLE; m.place(V2(-80.0, -80.0), 0.5); m.place(V2(-75.0, -80.0), 0.5) }
            features = store.doc.value.features.size
            bodies = store.scene.value.bodies.size
            on { store.selection.value = listOf(region(low), region(high)); store.start(NewFeature.LOFT) }
            waitTag("cad.inspector", 10_000)
            commit(features)
            compose.waitUntil(20_000) { store.scene.value.bodies.size > bodies }
            shot("loft")

            // A plate from a sketch of its own, and its flat pattern as DXF.
            val plateSketch = sketch(PlaneRef(PlaneBase.XY, -100.0)) { m -> m.tool = SketchTool.RECTANGLE; m.place(V2(100.0, 100.0), 0.5); m.place(V2(140.0, 130.0), 0.5) }
            features = store.doc.value.features.size
            on { store.selection.value = listOf(region(plateSketch)); store.start(NewFeature.SHEET_METAL) }
            waitTag("cad.inspector", 10_000)
            commit(features)
            val plate = store.doc.value.features.last().kind as FeatureKind.SheetMetal
            val dxf = store.flatPatternFile(plate, "Test plate")
            assertTrue(dxf.exists() && dxf.readText().contains("ENTITIES"))
            shot("plate")
        }
    }
}
