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
 * More CAD features on the OpenCascade kernel, each built on a block and then
 * undone: push/pull, draft, move/copy, plate and flanges (sheet metal) from
 * the sketch, the cylinder, sphere, cone, torus and coil primitives, and a
 * thread on the cylinder. Each must build without an error.
 */
@RunWith(AndroidJUnit4::class)
class CadMoreFeaturesTest {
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
        File(dir, "android-cad4-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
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

    @Test
    fun moreFeatures() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.startSketch")
            block()
            val top = topFace()
            assertTrue("top face", top > 0)

            fun changed(v: Double) = Math.abs(volume() - v) > 0.5
            feature(NewFeature.PUSH_PULL, listOf(CadPick.Face(0, topFace()))) { v, _ -> changed(v) }
            val side = store.scene.value.bodies[0].faces.indexOfFirst { it.planar && it.normal.x > 0.9 } + 1
            assertTrue("side face", side > 0)
            feature(NewFeature.DRAFT, listOf(CadPick.Face(0, side))) { v, _ -> changed(v) }
            feature(NewFeature.MOVE, emptyList()) { _, b -> store.scene.value.bodies.size >= b }
            // The plate is drawn on the block's own sketch, inside the block, so the part may not change: it must build.
            feature(NewFeature.SHEET_METAL, emptyList()) { _, _ -> true }
            feature(NewFeature.CYLINDER, emptyList()) { v, b -> store.scene.value.bodies.size > b || volume() > v + 0.5 }
            feature(NewFeature.SPHERE, emptyList()) { v, b -> store.scene.value.bodies.size > b || volume() > v + 0.5 }
            feature(NewFeature.CONE, emptyList()) { v, b -> store.scene.value.bodies.size > b || volume() > v + 0.5 }
            feature(NewFeature.TORUS, emptyList()) { v, b -> store.scene.value.bodies.size > b || volume() > v + 0.5 }
            feature(NewFeature.COIL, emptyList()) { v, b -> store.scene.value.bodies.size > b || volume() > v + 0.5 }

            // A thread on a cylinder's round face, kept while the thread is made.
            val features = store.doc.value.features.size
            compose.runOnIdle { store.selection.value = emptyList(); store.start(NewFeature.CYLINDER) }
            waitTag("cad.inspector", 10_000)
            compose.waitUntil(30_000) { !store.building.value }
            tap("cad.inspector.ok")
            compose.waitUntil(60_000) { store.edit.value == null && !store.building.value && store.doc.value.features.size == features + 1 }
            val cyl = store.scene.value.bodies.size - 1
            val round = store.scene.value.bodies[cyl].faces.indexOfFirst { !it.planar } + 1
            assertTrue("round face", round > 0)
            feature(NewFeature.THREAD, listOf(CadPick.Face(cyl, round))) { _, _ -> true }
            shot("done")
        }
    }
}
