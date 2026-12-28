package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.LibraryModel
import com.printdeck.android.model.SettingKey
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.QueueState
import java.io.File

/**
 * The library's tiles: the file type badge (shown, then hidden in Settings),
 * and "printed 1×" once a queued print of the model finishes.
 */
@RunWith(AndroidJUnit4::class)
class LibraryTilesTest {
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
        File(dir, "android-tiles-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun count(t: String) = compose.onAllNodesWithText(t).fetchSemanticsNodes().size
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun confirmClear() {
        clearNote()
        val all = compose.onAllNodesWithText("The plate is clear, start next")
        all[all.fetchSemanticsNodes().size - 1].performClick(); compose.waitForIdle()
    }

    @Test
    fun typeBadgeAndPrintCount() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            val lib = app.library
            compose.runOnIdle { lib.addDemoSamples() }
            compose.waitUntil(30_000) { lib.models.value.isNotEmpty() }
            compose.runOnIdle { app.settings.set(SettingKey.showFileType, true); app.settings.set(SettingKey.showPrintCount, true) }
            // Type badges show only when the library holds more than one kind of file, as on the iPad.
            val other = lib.models.value.last()
            compose.runOnIdle { lib.rename(other, other.name + ".stl") }
            compose.waitUntil(10_000) { lib.mixedFileTypes }
            val model = lib.models.value.first { LibraryModel.fileType(it.name) == "3MF" }
            val type = "STL"

            // The badge shows on the tile, and goes when turned off.
            compose.onNodeWithTag("tab.models").performClick()
            compose.waitUntil(20_000) { count(type) > 0 }
            val badges = count(type)
            shot("type-badge")
            compose.runOnIdle { app.settings.set(SettingKey.showFileType, false) }
            compose.waitUntil(10_000) { count(type) < badges }
            compose.runOnIdle { app.settings.set(SettingKey.showFileType, true) }

            // A queued print that finishes counts on the tile.
            compose.runOnIdle { lib.queue.value.forEach { lib.remove(it) }; lib.enqueue(listOf(model)) }
            compose.waitUntil(10_000) { lib.queue.value.size == 1 }
            compose.onNodeWithTag("tab.prints").performClick()
            compose.onNodeWithTag("prints.tab.0").performClick()
            waitTag("queue.start", 30_000)
            clearNote()
            compose.onNodeWithTag("queue.start").performClick()
            waitText("Is the build plate clear?", 10_000)
            confirmClear()
            compose.waitUntil(120_000) { lib.queue.value.firstOrNull()?.state is QueueState.Printing }
            compose.waitUntil(120_000) { app.printer.status.value?.state == uniffi.p1s_ffi.JobState.PRINTING }
            app.printer.trigger(uniffi.p1s_ffi.DemoEvent.FINISH_NOW)
            compose.waitUntil(180_000) { (lib.models.value.firstOrNull { it.id == model.id }?.printCount ?: 0u) >= 1u }
            compose.onNodeWithTag("tab.models").performClick()
            waitText("printed 1×", 20_000)
            shot("printed-once")
            compose.runOnIdle { app.settings.set(SettingKey.showPrintCount, false) }
            compose.waitUntil(10_000) { !hasText("printed 1×") }
            assertTrue((lib.models.value.first { it.id == model.id }.printCount) >= 1u)
            compose.runOnIdle { app.settings.remove(listOf(SettingKey.showFileType, SettingKey.showPrintCount)) }
        }
    }
}
