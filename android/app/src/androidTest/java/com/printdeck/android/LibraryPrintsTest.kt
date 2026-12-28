package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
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
 * The library (empty state, favorites, sort, rename, select many, remove and
 * undo, model detail) and the Prints tab's queue and history, on the demo
 * printer. Nothing here talks to a real printer or to any website.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class LibraryPrintsTest {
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
        File(dir, "android-library-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) {
        clearNote(); val node = compose.onNodeWithTag(tag)
        runCatching { node.performScrollTo() } // the model sheet's buttons have nothing to scroll
        node.performClick()
    }
    private fun tapText(text: String) { clearNote(); compose.onAllNodesWithText(text)[0].performClick(); compose.waitForIdle() }
    private fun longPress(tag: String) { clearNote(); compose.onNodeWithTag(tag).performScrollTo().performTouchInput { longClick() }; compose.waitForIdle() }

    @Test
    fun libraryQueueAndHistory() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("tab.models", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            val lib = app.library

            // Empty library first.
            compose.runOnIdle { lib.remove(lib.models.value) }
            compose.onNodeWithTag("tab.models").performClick()
            compose.onNodeWithTag("models.tab.0").performClick()
            waitText("No saved models yet", 20_000)
            shot("library-empty")

            // Two sample models.
            compose.runOnIdle { lib.addDemoSamples() }
            compose.waitUntil(30_000) { lib.models.value.size >= 2 }
            waitTag("library.grid")
            val first = lib.models.value[0]
            val second = lib.models.value[1]
            shot("library")

            // Favorite one, then show favorites only.
            longPress("model.${first.name}")
            tapText("Add to favorites")
            compose.waitUntil(10_000) { lib.models.value.first { it.id == first.id }.favorite }
            compose.onAllNodesWithContentDescription("Favorites only")[0].performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("model.${second.name}").fetchSemanticsNodes().isEmpty() }
            shot("favorites-only")
            compose.onAllNodesWithContentDescription("Favorites only")[0].performClick()
            waitTag("model.${second.name}")

            // Sort.
            compose.onAllNodesWithContentDescription("Sort")[0].performClick()
            compose.waitForIdle()
            shot("sort-menu")
            compose.onAllNodesWithText("Name")[0].performClick()

            // Rename.
            longPress("model.${second.name}")
            tapText("Rename")
            compose.waitForIdle()
            waitText("Rename model", 10_000)
            val field = compose.onAllNodes(hasSetTextAction() and hasText(second.name))[0]
            field.performTextReplacement("Renamed cube")
            tapText("Save")
            compose.waitUntil(10_000) { lib.models.value.any { it.name == "Renamed cube" } }

            // Select both and add them to the queue.
            val before = lib.queue.value.size
            val samples = lib.models.value.size
            tapText("Select")
            lib.models.value.forEach { m -> compose.onNodeWithTag("model.${m.name}").performScrollTo().performClick() }
            shot("select-many")
            tapText("Add to queue")
            compose.waitUntil(10_000) { lib.queue.value.size == before + samples }
            compose.waitUntil(5_000) { compose.onAllNodesWithText("Select models").fetchSemanticsNodes().isEmpty() }

            // Model detail: copies and Add to queue.
            tap("model.${first.name}")
            waitTag("model.detail")
            tap("detail.copiesUp")
            shot("model-detail")
            tap("detail.queue")
            compose.waitUntil(10_000) { lib.queue.value.size == before + samples + 1 }
            // Add to queue closes the sheet, as on the iPad.
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("model.detail").fetchSemanticsNodes().isEmpty() }

            // Remove, then Undo from the note.
            val count = lib.models.value.size
            longPress("model.${first.name}")
            tapText("Remove from library")
            compose.waitUntil(10_000) { lib.models.value.size == count - 1 }
            waitText("Undo", 10_000)
            compose.onAllNodesWithText("Undo")[0].performClick()
            compose.waitUntil(10_000) { lib.models.value.size == count }

            // Queue: reorder, remove, start the next print (asks if the plate is clear).
            compose.onNodeWithTag("tab.prints").performClick()
            compose.onNodeWithTag("prints.tab.0").performClick()
            waitTag("queue.row.0")
            shot("queue")
            compose.onAllNodesWithContentDescription("Actions for", substring = true)[1].performClick()
            tapText("Move up")
            compose.onAllNodesWithContentDescription("Actions for", substring = true)[0].performClick()
            compose.onNodeWithTag("queue.remove").performClick()
            compose.waitUntil(10_000) { lib.queue.value.size == before + samples }
            if (compose.onAllNodesWithTag("queue.start").fetchSemanticsNodes().isNotEmpty()) {
                tap("queue.start")
                waitText("plate", 10_000)
                shot("queue-plate-clear")
                tapText("Cancel")
            }

            // History: a stopped demo print shows up; Clear history asks first.
            compose.runOnIdle { app.printer.startDemoSampleForTest() }
            compose.waitUntil(90_000) { app.printer.status.value?.state == uniffi.p1s_ffi.JobState.PRINTING }
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.history.entries.value.isNotEmpty() }
            compose.onNodeWithTag("prints.tab.1").performClick()
            waitTag("history.row")
            shot("history")
            compose.onAllNodesWithContentDescription("Actions for", substring = true)[0].performClick()
            compose.waitForIdle()
            shot("history-menu")
            compose.onAllNodesWithText("Copy name")[0].performClick()
            tap("history.clear")
            waitText("Clear print history?", 10_000)
            tapText("Cancel")
            assertTrue(app.history.entries.value.isNotEmpty())
        }
    }
}
