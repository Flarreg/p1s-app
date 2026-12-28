package com.printdeck.android

import android.content.Intent
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.printdeck.android.ui.Buzz
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Settings › Appearance › Haptics: with it on, the light switch and a tab
 * change buzz, as on the iPad; with it off, nothing does.
 */
@RunWith(AndroidJUnit4::class)
class HapticsTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()

    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun light() = app.printer.status.value?.chamberLight == true
    private fun flipLight() {
        val was = light()
        clearNote()
        compose.onNodeWithTag("light.switch").performScrollTo().performClick()
        compose.waitUntil(30_000) { light() != was }
        compose.waitForIdle()
        Thread.sleep(500)
    }

    @Test
    fun hapticsSetting() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.chamberLight != null }

            // On (the default): the light and a tab change can be felt.
            assertTrue(app.prefs.bool("pref.haptics", true))
            var before = Buzz.count
            flipLight()
            assertTrue("the light switch buzzes", Buzz.count > before)
            before = Buzz.count
            compose.onNodeWithTag("tab.controls").performClick(); compose.waitForIdle()
            assertTrue("a tab change buzzes", Buzz.count > before)
            compose.onNodeWithTag("tab.printer").performClick()
            waitTag("light.switch", 20_000)

            // Off: nothing buzzes, banners included.
            compose.runOnIdle { app.prefs.set("pref.haptics", false) }
            compose.waitForIdle()
            before = Buzz.count
            flipLight()
            compose.onNodeWithTag("tab.controls").performClick(); compose.waitForIdle()
            compose.onNodeWithTag("tab.printer").performClick()
            waitTag("light.switch", 20_000)
            flipLight()
            assertEquals(before, Buzz.count)
            compose.runOnIdle { app.prefs.remove(listOf("pref.haptics")) }
        }
    }
}
