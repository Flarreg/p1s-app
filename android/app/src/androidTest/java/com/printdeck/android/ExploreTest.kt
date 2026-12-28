package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.hasTestTag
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
 * Explore with no Thingiverse token, so nothing is fetched from any site:
 * the Connect Thingiverse card, every browser site listed, and the Explore and
 * slicer settings. Opening a site would load it from the internet, so this
 * test doesn't.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class ExploreTest {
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
        File(dir, "android-explore-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun exploreWithoutAToken() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            assertTrue("This test must run with no token, so no site is contacted", app.explore.exploreSettings.value.thingiverseToken.isNullOrEmpty())
            compose.onNodeWithTag("tab.models").performClick()
            compose.onNodeWithTag("models.tab.1").performClick()
            waitText("Connect Thingiverse")
            shot("explore")

            // Every site that opens in the browser is listed.
            val sites = app.explore.browserSources
            assertTrue("at least 11 browser sites, found ${sites.size}", sites.size >= 11)
            for (s in sites) {
                compose.onNodeWithTag("explore.grid").performScrollToNode(hasTestTag("site.${s.id}"))
                waitTag("site.${s.id}", 5_000)
            }
            shot("sites")

            // Explore and slicer settings, at the top of the page.
            compose.onNodeWithTag("explore.grid").performScrollToIndex(0)
            waitTag("explore.settings", 10_000)
            compose.onNodeWithTag("explore.settings").performClick()
            waitTag("explore.token")
            waitText("Computer address")
            shot("explore-settings")
            compose.onAllNodesWithText("Cancel")[0].performClick()
        }
    }
}
