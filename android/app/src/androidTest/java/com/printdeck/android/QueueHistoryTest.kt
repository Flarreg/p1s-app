package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.PrintHistory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.QueueState
import java.io.File

/**
 * The queue's states (empty, waiting, printing, failed), Start the next print with
 * "Is the build plate clear?", Try again and Clear finished; the history's Show
 * filter, Delete and select many. On the demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class QueueHistoryTest {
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
        File(dir, "android-queue-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun tapText(text: String) {
        clearNote(); val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }   // menus and dialogs have nothing to scroll
        node.performClick(); compose.waitForIdle()
    }
    /** The dialog's button: the queue card behind it can carry the same words. */
    private fun confirmClear() {
        clearNote()
        val all = compose.onAllNodesWithText("The plate is clear, start next")
        all[all.fetchSemanticsNodes().size - 1].performClick(); compose.waitForIdle()
    }
    private fun rows() = compose.onAllNodesWithTag("history.row").fetchSemanticsNodes().size

    @Test
    fun queueStatesAndHistory() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            val lib = app.library
            compose.runOnIdle { lib.addDemoSamples() }
            compose.waitUntil(30_000) { lib.models.value.isNotEmpty() }

            // History: three prints, one of each outcome.
            val now = System.currentTimeMillis()
            compose.runOnIdle {
                app.history.clear()
                app.history.addForTest(listOf(
                    PrintHistory.Entry(name = "Finished cube", started = now - 3_600_000, ended = now - 60_000, outcome = PrintHistory.Outcome.FINISHED, totalLayers = 50u, errorCode = null),
                    PrintHistory.Entry(name = "Failed bracket", started = now - 7_200_000, ended = now - 120_000, outcome = PrintHistory.Outcome.FAILED, totalLayers = 80u, errorCode = "0300-4000"),
                    PrintHistory.Entry(name = "Canceled vase", started = now - 9_000_000, ended = now - 180_000, outcome = PrintHistory.Outcome.CANCELLED, totalLayers = null, errorCode = null),
                ))
            }
            compose.onNodeWithTag("tab.prints").performClick()
            compose.onNodeWithTag("prints.tab.1").performClick()
            compose.waitUntil(10_000) { rows() == 3 }
            shot("history")
            tap("history.show.FAILED"); compose.waitUntil(5_000) { rows() == 1 }
            assertTrue(hasText("Failed bracket"))
            tap("history.show.FINISHED"); compose.waitUntil(5_000) { rows() == 1 && hasText("Finished cube") }
            tap("history.show.ALL"); compose.waitUntil(5_000) { rows() == 3 }

            // Delete one from its menu.
            clearNote()
            compose.onAllNodesWithContentDescription("Actions for Canceled vase")[0].performClick()
            tapText("Delete")
            compose.waitUntil(5_000) { app.history.entries.value.size == 2 }

            // Select many: a long press starts it, then Select all and Delete 2 prints.
            clearNote()
            compose.onAllNodesWithTag("history.row")[0].performScrollTo().performTouchInput { longClick() }
            waitTag("history.selectBar", 5_000)
            assertTrue(hasText("1 selected"))
            tapText("Select all")
            waitText("Delete 2 prints", 5_000)
            shot("history-select")
            tap("history.deleteSelected")
            compose.waitUntil(5_000) { app.history.entries.value.isEmpty() }
            waitText("No prints yet", 5_000)

            // Queue: empty, then one waiting print.
            compose.runOnIdle { lib.queue.value.forEach { lib.remove(it) } }
            compose.onNodeWithTag("prints.tab.0").performClick()
            compose.waitUntil(10_000) { lib.queue.value.isEmpty() }
            waitText("The queue is empty", 10_000)
            shot("queue-empty")
            val model = lib.models.value.first()
            compose.runOnIdle { lib.enqueue(listOf(model)) }
            compose.waitUntil(10_000) { lib.queue.value.size == 1 }
            assertTrue(lib.queue.value[0].state is QueueState.Waiting)
            waitTag("queue.start", 30_000)
            shot("queue-waiting")

            // Start the next print asks if the plate is clear first.
            tap("queue.start")
            waitText("Is the build plate clear?", 10_000)
            confirmClear()
            compose.waitUntil(120_000) { lib.queue.value.firstOrNull()?.state is QueueState.Printing }
            shot("queue-printing")

            // Stopping it leaves the item failed; Try again puts it back to waiting.
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(90_000) { lib.queue.value.firstOrNull()?.state is QueueState.Failed }
            compose.waitUntil(30_000) { !app.printer.status.value!!.jobActive }
            shot("queue-failed")
            clearNote()
            compose.onAllNodesWithContentDescription("Actions for", substring = true)[0].performClick()
            tapText("Try again")
            compose.waitUntil(10_000) { lib.queue.value.firstOrNull()?.state is QueueState.Waiting }

            // Stop it again, then Clear finished takes the failed item off.
            tap("queue.start")
            waitText("Is the build plate clear?", 10_000)
            confirmClear()
            compose.waitUntil(120_000) { lib.queue.value.firstOrNull()?.state is QueueState.Printing }
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(90_000) { lib.queue.value.firstOrNull()?.state is QueueState.Failed }
            tap("queue.clearFinished")
            compose.waitUntil(10_000) { lib.queue.value.isEmpty() }
            assertEquals(0, lib.queue.value.size)
            // The two stopped prints went into the history.
            compose.waitUntil(30_000) { app.history.entries.value.size >= 2 }
        }
    }
}
