package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.printdeck.android.model.cad.Kernel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * CAD designs and history: rename, duplicate, new, open and delete a design;
 * roll back, suppress and undo in the history; export STL, 3MF and STEP; and
 * Print, which asks for a slice server when none is set up.
 */
@RunWith(AndroidJUnit4::class)
class CadDesignsTest {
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
        File(dir, "android-cad2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun tap(tag: String) { compose.onNodeWithTag(tag).performClick(); compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun menu(item: String) { tap("cad.docmenu"); lastText(item).performClick(); compose.waitForIdle() }
    private val store get() = app.cad
    private fun back() = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()

    /** A 40 × 30 block: a rectangle on the ground, extruded. */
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

    @Test
    fun designsHistoryExportAndPrint() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.more", 60_000)
            assertTrue("CAD kernel: ${Kernel.loadError}", Kernel.available)
            compose.onNodeWithTag("tab.more").performClick()
            compose.onNodeWithTag("more.cad").performScrollTo().performClick()
            waitTag("cad.screen")
            waitTag("cad.startSketch")
            block()

            // Rename the design.
            menu("Rename…")
            compose.onAllNodes(hasSetTextAction())[0].performTextReplacement("Bracket")
            lastText("Rename").performClick()
            compose.waitUntil(5_000) { store.doc.value.name == "Bracket" }
            val bracket = store.doc.value.id

            // Duplicate it, then a new empty design, then open Bracket again.
            val count = store.documents.value.size
            menu("Duplicate")
            compose.waitUntil(10_000) { store.documents.value.size == count + 1 && store.doc.value.id != bracket }
            compose.waitUntil(20_000) { store.scene.value.bodies.size == 1 }
            menu("New design")
            compose.waitUntil(10_000) { store.documents.value.size == count + 2 && store.doc.value.features.isEmpty() }
            waitTag("cad.startSketch")
            shot("new-design")
            menu("Bracket")
            compose.waitUntil(20_000) { store.doc.value.id == bracket && store.scene.value.bodies.size == 1 }

            // Delete the empty one: it asks first.
            val empty = store.documents.value.first { it.id != bracket && it.name != "Bracket" && store.doc.value.id != it.id }
            compose.runOnIdle { store.openDocument(empty.id) }
            compose.waitUntil(10_000) { store.doc.value.id == empty.id }
            menu("Delete design…")
            waitText("This can't be undone", 5_000)
            shot("delete-design")
            lastText("Delete design").performClick()
            compose.waitUntil(10_000) { store.documents.value.none { it.id == empty.id } }
            if (store.doc.value.id != bracket) { compose.runOnIdle { store.openDocument(bracket) }; compose.waitUntil(20_000) { store.doc.value.id == bracket } }
            compose.waitUntil(20_000) { store.scene.value.bodies.size == 1 }

            // History: roll back to the sketch (no body), back to the end, suppress, undo.
            val features = store.doc.value.features.size
            assertTrue(features >= 2)
            compose.onAllNodesWithContentDescription("More for", substring = true)[0].performClick()
            lastText("Roll back to here").performClick()
            compose.waitUntil(20_000) { store.scene.value.bodies.isEmpty() }
            shot("rolled-back")
            compose.runOnIdle { store.setRollback(null) }
            compose.waitUntil(20_000) { store.scene.value.bodies.size == 1 }
            compose.onAllNodesWithContentDescription("More for", substring = true)[features - 1].performClick()
            lastText("Suppress").performClick()
            compose.waitUntil(20_000) { store.scene.value.bodies.isEmpty() }
            compose.onAllNodesWithContentDescription("Undo")[0].performClick()
            compose.waitUntil(20_000) { store.scene.value.bodies.size == 1 }

            // Export: each format writes its file and offers the share sheet.
            for ((label, ext) in listOf("STL" to "stl", "3MF" to "3mf", "STEP" to "step")) {
                tap("cad.export")
                lastText(label).performClick()
                val dir = File(app.cacheDir, "")
                compose.waitUntil(30_000) { app.cacheDir.walkTopDown().any { it.name == "Bracket.$ext" && it.length() > 0 } }
                Thread.sleep(1500)
                back()
                compose.waitForIdle()
                assertTrue(dir.exists())
            }

            // Print: with no slice server, it says the file needs slicing and offers to set one up.
            waitTag("cad.print")
            tap("cad.print")
            waitText("This file needs slicing", 60_000)
            shot("needs-slicing")
            lastText("Set up slice server").performClick()
            compose.waitUntil(20_000) { has("settings.open.EXPLORE") || hasText("Explore and slicer") }
            if (hasText("Cancel")) lastText("Cancel").performClick()
            assertEquals(bracket, store.doc.value.id)
        }
    }
}
