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
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Settings › Appearance: the preview, accent, background, surfaces, density
 * (the preview gets shorter), motion, pure black and alert colours, then
 * Restore appearance defaults puts every one back.
 */
@RunWith(AndroidJUnit4::class)
class AppearanceTest {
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
        File(dir, "android-appearance-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun choose(row: String, option: String) {
        compose.onAllNodesWithText(row)[0].performScrollTo().performClick()
        compose.waitForIdle()
        lastText(option).performClick()
        compose.waitForIdle()
    }
    private fun pref(key: String, default: String) = app.prefs.string(key, default)
    private fun previewHeight() = compose.onNodeWithTag("appearance.preview").fetchSemanticsNode().size.height

    @Test
    fun appearanceChoicesAndRestore() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:APPEARANCE" }
            waitTag("settings.open.APPEARANCE", 20_000)
            waitTag("appearance.preview")
            val comfortable = previewHeight()

            compose.onNodeWithTag("accent.blue").performScrollTo().performClick()
            compose.waitUntil(5_000) { pref("pref.accent", "green") == "blue" }
            choose("Background", "Tinted")
            assertEquals("tinted", pref("pref.background", "plain"))
            choose("Surfaces", "Solid")
            assertEquals("solid", pref("pref.surface", "glass"))
            choose("Density", "Compact")
            assertEquals("compact", pref("pref.density", "comfortable"))
            compose.waitUntil(5_000) { previewHeight() < comfortable }
            choose("Motion", "Reduced")
            assertEquals("reduced", pref("pref.motion", "full"))
            compose.runOnIdle {
                app.settings.set(SettingKey.trueBlack, true)
                app.settings.set(SettingKey.alertColors, "safe")
            }
            compose.onNodeWithTag("appearance.preview").performScrollTo()
            shot("changed")

            // Restore appearance defaults: asks first, then everything is back.
            compose.onAllNodesWithText("Restore appearance defaults")[0].performScrollTo().performClick()
            lastText("Restore").performClick()
            compose.waitUntil(5_000) { pref("pref.density", "comfortable") == "comfortable" }
            assertEquals("green", pref("pref.accent", "green"))
            assertEquals("plain", pref("pref.background", "plain"))
            assertEquals("glass", pref("pref.surface", "glass"))
            assertEquals("full", pref("pref.motion", "full"))
            assertTrue(app.settings.isDefault(com.printdeck.android.model.Settings.def(SettingKey.trueBlack)!!))
            assertTrue(app.settings.isDefault(com.printdeck.android.model.Settings.def(SettingKey.alertColors)!!))
            compose.waitUntil(5_000) { previewHeight() == comfortable }
            shot("restored")
        }
    }
}
