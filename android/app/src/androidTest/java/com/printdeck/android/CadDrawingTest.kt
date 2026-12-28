package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.click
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
import androidx.compose.ui.test.performTextClearance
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
 * A CAD drawing of a block: standard views, overall dimensions, the title
 * block (Title), then export as PDF and DXF. The share sheet each opens is
 * closed; the files are checked on disk.
 */
@RunWith(AndroidJUnit4::class)
class CadDrawingTest {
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
        File(dir, "android-cad5-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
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
    fun drawingTitleBlockAndExport() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.startSketch")
            block()

            tap("cad.partmenu")
            compose.onAllNodesWithText("Drawings")[0].performClick()
            compose.onAllNodesWithText("New drawing")[0].performClick()
            waitTag("drawing.screen")
            compose.waitUntil(60_000) { store.doc.value.drawingList.firstOrNull()?.views?.size == 4 }
            tap("drawing.add")
            compose.onAllNodesWithText("Overall dimensions")[0].performClick()
            compose.waitUntil(20_000) { (store.doc.value.drawingList.firstOrNull()?.dimensions?.size ?: 0) >= 6 }

            // A note: the Note tool, a tap on the sheet, then its words.
            compose.onAllNodesWithText("Note")[0].performClick()
            compose.onNodeWithTag("drawing.sheet").performTouchInput { click(Offset(width * 0.85f, height * 0.15f)) }
            waitTag("drawing.note.text", 10_000)
            compose.onNodeWithTag("drawing.note.text").performTextClearance()
            compose.onNodeWithTag("drawing.note.text").performTextInput("Break sharp edges")
            compose.onAllNodesWithText("Done").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
            compose.waitUntil(10_000) { store.doc.value.drawingList.firstOrNull()?.notes?.any { it.text == "Break sharp edges" } == true }

            // The title block.
            compose.onAllNodesWithContentDescription("Sheet")[0].performClick()
            waitTag("drawing.settings", 10_000)
            compose.onNode(hasSetTextAction() and hasText("Title")).performScrollTo().performTextInput("Test bracket")
            compose.waitUntil(5_000) { store.doc.value.drawingList.firstOrNull()?.title?.contains("Test bracket") == true }
            shot("title-block")
            compose.onAllNodesWithText("Done").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
            compose.waitUntil(5_000) { !has("drawing.settings") }
            val title = store.doc.value.drawingList.first().title

            // PDF, then DXF: each goes to the share sheet, which is closed here.
            File(store.exportDir, "$title.pdf").delete(); File(store.exportDir, "$title.dxf").delete()
            tap("drawing.export")
            compose.onAllNodesWithText("PDF")[0].performClick()
            val pdf = File(store.exportDir, "$title.pdf")
            compose.waitUntil(20_000) { pdf.exists() && pdf.length() > 1000 }
            assertTrue(String(pdf.readBytes().copyOf(5)) == "%PDF-")
            device.pressBack(); Thread.sleep(1500)
            waitTag("drawing.screen", 10_000)
            tap("drawing.export")
            compose.onAllNodesWithText("DXF")[0].performClick()
            val dxf = File(store.exportDir, "$title.dxf")
            compose.waitUntil(20_000) { dxf.exists() && dxf.length() > 200 }
            val text = dxf.readText()
            assertTrue(text.contains("ENTITIES") && text.contains("LINE") && text.contains("VISIBLE"))
            device.pressBack(); Thread.sleep(1500)
            waitTag("drawing.screen", 10_000)
            tap("drawing.done")
            waitTag("cad.screen")
        }
    }
}
