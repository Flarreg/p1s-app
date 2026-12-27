package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.model.PrintHistory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.JobState
import java.io.File

/**
 * Printing start to finish on the demo printer, checked step by step, as the
 * iPad's print tests do: the print screen (cost, Save to library, Add to
 * print queue), the upload, Skip parts during the print, Stop, a print that
 * runs to the end, the history it leaves and the filament taken off the roll.
 * Runs after a fresh install. Nothing here talks to a real printer.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class PrintFlowTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(800)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-flow-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitTag(tag: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }

    private fun waitText(text: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }

    private fun open(match: String) {
        val (name, bytes) = kotlinx.coroutines.runBlocking {
            val f = app.printer.listFiles().first { !it.isDir && it.name.contains(match) }
            f.name to app.printer.downloadFile(f.name)
        }
        app.incoming.open(IncomingFile(name, bytes))
    }

    private fun upload() {
        waitTag("print.start", 30_000)
        compose.waitUntil(30_000) { compose.onNodeWithTag("print.start").fetchSemanticsNode().config.contains(androidx.compose.ui.semantics.SemanticsProperties.Disabled).not() }
        // A system dialog over the app can swallow a tap: tap again if the question doesn't come.
        var asked = false
        for (attempt in 1..3) {
            compose.onNodeWithTag("print.start").performClick()
            asked = runCatching { waitText("Upload and print", 10_000) }.isSuccess
            if (asked) break
        }
        assertTrue("Tapping Print should ask before uploading", asked)
        compose.onAllNodesWithText("Upload and print")[0].performClick()
        waitTag("job.pause", 120_000)
    }

    @Test
    fun printStartToFinish() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // The print screen: cost from the default $20 a kg, then Save and Add to queue.
            open("four-test-cubes")
            waitTag("print.start", 30_000)
            waitText("$")
            shot("print-screen-cost")
            compose.onNodeWithTag("print.save").performClick()
            compose.onNodeWithTag("print.saveLibrary").performClick()
            compose.waitUntil(10_000) { app.library.models.value.any { it.name.startsWith("four-test-cubes") } }
            compose.onNodeWithTag("print.save").performClick()
            compose.onNodeWithTag("print.addQueue").performClick()
            compose.waitUntil(10_000) { app.library.queue.value.size == 1 }

            // Upload and print, then skip one part while it runs.
            upload()
            assertNotNull("The app should remember the job it sent", app.printer.lastSent.value)
            compose.onNodeWithTag("job.skip").performClick()
            waitTag("skip.part.1", 60_000)
            shot("skip-parts")
            compose.onNodeWithTag("skip.part.1").performClick()
            compose.onNodeWithTag("skip.confirm").performClick()
            waitText("Skip this part?")
            shot("skip-confirm")
            compose.onAllNodesWithText("Skip part")[1].performClick()
            compose.waitUntil(60_000) { app.printer.status.value?.skippedParts?.isNotEmpty() == true }

            // Stop: the history gets a canceled entry.
            compose.onNodeWithTag("job.stop").performClick()
            waitText("Stop this print?")
            compose.onAllNodesWithText("Stop print")[0].performClick()
            compose.waitUntil(60_000) { app.history.entries.value.isNotEmpty() }
            val stopped = app.history.entries.value.first()
            assertTrue("Stopped job is named for the file: ${stopped.name}", stopped.name.contains("four-test-cubes"))
            assertEquals(PrintHistory.Outcome.CANCELLED, stopped.outcome)
            waitTag("dashboard.startPrint", 90_000)

            // A print that runs to the end: Finished in history, and its
            // filament is counted off the roll it used. (Bambu rolls with a tag,
            // as in the demo AMS, then follow the printer's own reading.)
            open("calibration-cube")
            waitTag("print.start", 30_000)
            upload()
            assertTrue("The print's grams should wait to come off the roll", app.spools.hasPending)
            shot("printing")
            compose.waitUntil(15 * 60_000L) { app.printer.status.value?.state == JobState.FINISHED || app.history.entries.value.size >= 2 }
            compose.waitUntil(60_000) { app.history.entries.value.size >= 2 }
            val done = app.history.entries.value.first()
            assertEquals(PrintHistory.Outcome.FINISHED, done.outcome)
            assertNotNull("The app saw the job start, so it has a start time", done.started)
            assertTrue("The finished print's grams should have come off the roll", !app.spools.hasPending)
            shot("finished")
        }
    }
}
