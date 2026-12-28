package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNode
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.performTextInput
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
 * CAD beyond features: the Find tool starts a cylinder, Check interference
 * finds it running into the block, a body's color and Hide, the history's
 * rename, reorder and edit with Flip side, Import STEP of the part's own
 * export, and the viewport's view angles, edges, grid and section view.
 */
@RunWith(AndroidJUnit4::class)
class CadBodiesTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val store get() = app.cad
    private val device get() = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-cad6-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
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

    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun hasDesc(d: String) = compose.onAllNodesWithContentDescription(d).fetchSemanticsNodes().isNotEmpty()

    @Test
    fun bodiesHistoryViewport() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.startSketch")
            block()

            // Find tool: typing finds Cylinder, and a tap starts it.
            tap("cad.more")
            lastText("Find tool").performClick()
            waitTag("cad.finder", 10_000)
            compose.onNodeWithTag("cad.finder.query").performTextInput("cylind")
            compose.waitUntil(5_000) { compose.onAllNodesWithText("Cylinder").fetchSemanticsNodes().isNotEmpty() }
            shot("find-tool")
            lastText("Cylinder").performClick()
            waitTag("cad.inspector", 10_000)
            compose.waitUntil(30_000) { !store.building.value }
            tap("cad.inspector.ok")
            compose.waitUntil(60_000) { store.edit.value == null && !store.building.value && store.scene.value.bodies.size == 2 }

            // Check interference: the cylinder stands in the block.
            tap("cad.partmenu")
            lastText("Check interference").performClick()
            waitTag("cad.interference", 10_000)
            compose.waitUntil(60_000) { hasText("Overlap ") || has("interference.none") }
            shot("interference")
            assertTrue("the cylinder overlaps the block", hasText("Overlap "))
            lastText("Done").performClick()
            compose.waitUntil(5_000) { !has("cad.interference") }

            // A body's color, and Hide then Show.
            compose.runOnIdle { store.setBodyColor(1, "#3DA5E0") }
            compose.waitUntil(10_000) { store.doc.value.bodyColors[1] == "#3DA5E0" }
            compose.runOnIdle { store.toggleBodyHidden(1) }
            compose.waitUntil(20_000) { store.scene.value.bodies.getOrNull(1)?.hidden == true }
            compose.runOnIdle { store.toggleBodyHidden(1) }
            compose.waitUntil(20_000) { store.scene.value.bodies.getOrNull(1)?.hidden == false }

            // History: rename, reorder (and back), then edit the extrude with Flip side.
            val features = store.doc.value.features
            val extrude = features.first { it.kind is com.printdeck.android.model.cad.FeatureKind.Extrude }
            compose.runOnIdle { store.renameFeature(extrude.id, "Base block") }
            compose.waitUntil(5_000) { store.doc.value.features.any { it.id == extrude.id && it.name == "Base block" } }
            val last = store.doc.value.features.size - 1
            val cylId = store.doc.value.features[last].id
            compose.runOnIdle { store.moveFeature(last, last - 1) }
            compose.waitUntil(10_000) { store.doc.value.features[last - 1].id == cylId }
            compose.runOnIdle { store.undo() }
            compose.waitUntil(10_000) { store.doc.value.features[last].id == cylId && !store.building.value }
            val volumeBefore = volume()
            compose.runOnIdle {
                store.beginEditing(extrude.id)
                store.updateKind { k -> (k as com.printdeck.android.model.cad.FeatureKind.Extrude).copy(flip = true) }
            }
            compose.waitUntil(30_000) { !store.building.value }
            tap("cad.inspector.ok")
            compose.waitUntil(60_000) { store.edit.value == null && !store.building.value }
            val flipped = store.doc.value.features.first { it.id == extrude.id }.kind as com.printdeck.android.model.cad.FeatureKind.Extrude
            assertTrue(flipped.flip)
            assertTrue("flipped extrude builds: ${store.featureError(extrude.id)}", store.featureError(extrude.id) == null)
            compose.waitUntil(10_000) { Math.abs(volume() - volumeBefore) < 1.0 }

            // Import STEP: the part's own STEP export comes back as bodies.
            val step = kotlinx.coroutines.runBlocking { store.exportStep() }
            assertTrue(step.length() > 500)
            val bodies = store.scene.value.bodies.size
            compose.runOnIdle { store.importStep(step.readBytes(), "copy.step") }
            compose.waitUntil(60_000) { !store.building.value && store.scene.value.bodies.size > bodies }
            assertTrue(store.scene.value.errors.isEmpty())

            // Viewport: a view angle, Reset view, edges, grid and the section view.
            clearNote()
            compose.onAllNodesWithContentDescription("View angle")[0].performClick()
            lastText("Top").performClick()
            compose.onAllNodesWithContentDescription("Reset view")[0].performClick()
            compose.onAllNodesWithContentDescription("Hide edges")[0].performClick()
            compose.waitUntil(5_000) { hasDesc("Show edges") }
            compose.onAllNodesWithContentDescription("Hide grid")[0].performClick()
            compose.waitUntil(5_000) { hasDesc("Show grid") }
            tap("cad.more")
            lastText("Section view").performClick()
            waitTag("cad.section", 10_000)
            shot("section")
            tap("cad.more")
            lastText("Close section").performClick()
            compose.waitUntil(5_000) { !has("cad.section") }
            compose.onAllNodesWithContentDescription("Show edges")[0].performClick()
            compose.onAllNodesWithContentDescription("Show grid")[0].performClick()
        }
    }
}
