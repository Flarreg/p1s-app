package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.SettingKey
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Filament rolls: Settings › Filament and cost lists each loaded roll; the roll
 * editor sets the roll weight and "This is a new roll"; a roll running low
 * raises an alert whose "I loaded a new roll" clears it. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class FilamentRollsTest {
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
        File(dir, "android-rolls-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }

    @Test
    fun rollEditorAndLowRoll() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.runOnIdle { app.settings.set(SettingKey.spoolTracking, true) }
            compose.waitUntil(30_000) { app.spools.spools.value.isNotEmpty() }
            // A roll without a Bambu tag: the phone keeps its count, so the editor's numbers stand.
            val untagged = app.printer.status.value?.ams?.flatMap { it.trays }?.filter { it.loaded && it.remainingPercent == null }?.map { it.index }.orEmpty()
            compose.waitUntil(30_000) { app.spools.spools.value.any { it.tray in untagged } }
            val roll = app.spools.spools.value.first { it.tray in untagged }

            // The roll editor: 100 g more on the roll weight, then This is a new roll, Save.
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:FILAMENT" }
            waitTag("settings.open.FILAMENT", 20_000)
            waitTag("spool.${roll.tray}")
            tap("spool.${roll.tray}")
            waitTag("spool.editor", 5_000)
            tap("spool.fullUp"); tap("spool.fullUp")
            tap("spool.new")
            shot("roll-editor")
            tap("spool.save")
            compose.waitUntil(5_000) { !has("spool.editor") }
            val edited = app.spools.spool(roll.tray)!!
            assertEquals(roll.fullGrams + 100, edited.fullGrams, 0.01)
            assertEquals(edited.fullGrams, edited.gramsLeft, 0.01)
            assertEquals(false, edited.guessed)
            waitText("${edited.gramsLeft.toInt()} g left", 5_000)

            // Running low: the alert says so, and I loaded a new roll clears it.
            compose.runOnIdle { app.spools.set(roll.tray, 10.0) }
            val id = "spool:${roll.tray}"
            compose.waitUntil(20_000) { app.alerts.current.value.any { it.id == id } }
            compose.runOnIdle { app.openPage.value = null }
            compose.onNodeWithTag("tab.printer").performClick()
            val title = app.alerts.current.value.first { it.id == id }.title
            waitText(title, 20_000)
            clearNote()
            compose.onAllNodesWithText(title, substring = true)[0].performScrollTo().performClick()
            waitText("I loaded a new roll", 10_000)
            shot("low-roll")
            clearNote()
            compose.onAllNodesWithText("I loaded a new roll")[0].performScrollTo().performClick()
            compose.waitUntil(20_000) { app.alerts.current.value.none { it.id == id } }
            assertEquals(edited.fullGrams, app.spools.spool(roll.tray)!!.gramsLeft, 0.01)
        }
    }
}
