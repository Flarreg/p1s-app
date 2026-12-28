package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.printdeck.android.model.PrintHistory
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Search everything, as the iPad's command palette: an action (the light), a
 * Settings page and a library model each found by a word and run from the
 * list; and the shared list search finding a print with a typo in its name.
 */
@RunWith(AndroidJUnit4::class)
class SearchTest {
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
        File(dir, "android-search-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun search(words: String) {
        clearNote()
        compose.onNodeWithTag("tab.printer").performClick()
        waitTag("open.search")
        compose.onNodeWithTag("open.search").performClick()
        waitTag("search.screen", 10_000)
        compose.onAllNodesWithTag("search.field").let { it[it.fetchSemanticsNodes().size - 1] }.performTextReplacement(words)
        compose.waitForIdle()
    }
    private fun rows() = compose.onAllNodesWithTag("history.row").fetchSemanticsNodes().size

    @Test
    fun searchEverythingAndListSearch() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.runOnIdle { app.library.addDemoSamples() }
            compose.waitUntil(30_000) { app.library.models.value.isNotEmpty() }

            // An action: the chamber light.
            val light = app.printer.status.value?.chamberLight ?: false
            search("light")
            waitTag("search.light", 10_000)
            shot("search-light")
            compose.onNodeWithTag("search.light").performClick()
            compose.waitUntil(30_000) { app.printer.status.value?.chamberLight == !light }

            // A Settings page.
            search("fahrenheit")
            waitTag("search.settings:UNITS", 10_000)
            compose.onNodeWithTag("search.settings:UNITS").performClick()
            waitTag("settings.open.UNITS", 20_000)
            UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()
            compose.runOnIdle { app.openPage.value = null }

            // A library model, by the start of its name.
            val m = app.library.models.value.first()
            search(m.name.take(6))
            waitTag("search.model:${m.id}", 10_000)
            compose.onNodeWithTag("search.model:${m.id}").performClick()
            waitTag("model.detail", 20_000)
            shot("model-from-search")
            UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()

            // The shared list search: a print found with a typo, and nothing for nonsense.
            val now = System.currentTimeMillis()
            compose.runOnIdle {
                app.history.clear()
                app.history.addForTest(listOf(
                    PrintHistory.Entry(name = "Calibration cube", started = now - 3_600_000, ended = now - 60_000, outcome = PrintHistory.Outcome.FINISHED, totalLayers = 50u, errorCode = null),
                    PrintHistory.Entry(name = "Phone stand", started = now - 7_200_000, ended = now - 120_000, outcome = PrintHistory.Outcome.FINISHED, totalLayers = 80u, errorCode = null),
                ))
            }
            compose.onNodeWithTag("tab.prints").performClick()
            compose.onNodeWithTag("prints.tab.1").performClick()
            compose.waitUntil(10_000) { rows() == 2 }
            compose.onAllNodesWithTag("search.field")[0].performScrollTo().performTextReplacement("calibraton")
            compose.waitUntil(10_000) { rows() == 1 && hasText("Calibration cube") }
            shot("typo")
            compose.onAllNodesWithTag("search.field")[0].performTextReplacement("zzqqxx")
            waitText("No prints match.", 10_000)
            compose.onAllNodesWithTag("search.field")[0].performTextReplacement("")
            compose.waitUntil(10_000) { rows() == 2 }
            compose.runOnIdle { app.history.clear() }
        }
    }
}
