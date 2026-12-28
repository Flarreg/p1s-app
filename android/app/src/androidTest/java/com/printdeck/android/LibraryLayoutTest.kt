package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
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
 * Settings › Library: tile size makes the tiles bigger in the grid, and
 * Favorites first puts a favorite ahead of the rest whatever the sort.
 */
@RunWith(AndroidJUnit4::class)
class LibraryLayoutTest {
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
        File(dir, "android-library2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String) { clearNote(); val node = compose.onAllNodesWithText(text)[0]; runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun openLibrarySettings() {
        compose.onNodeWithTag("tab.more").performClick()
        compose.runOnIdle { app.openPage.value = "settings:LIBRARY" }
        waitTag("settings.open.LIBRARY", 20_000)
    }
    private fun tileWidth(name: String) = compose.onNodeWithTag("model.$name").fetchSemanticsNode().size.width

    @Test
    fun tileSizeAndFavoritesFirst() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            val lib = app.library
            compose.runOnIdle { lib.addDemoSamples() }
            compose.waitUntil(30_000) { lib.models.value.size >= 2 }

            compose.onNodeWithTag("tab.models").performClick()
            val first = lib.models.value.first()
            waitTag("model.${first.name}")
            val medium = tileWidth(first.name)

            // Large tiles.
            openLibrarySettings()
            compose.onNodeWithTag("setting.${SettingKey.tileSize}").performScrollTo().performClick()
            tapText("Large")
            assertEquals("large", app.settings.string(SettingKey.tileSize))
            back(); back()
            compose.onNodeWithTag("tab.models").performClick()
            waitTag("model.${first.name}")
            val large = tileWidth(first.name)
            assertTrue("large tiles ($large) wider than medium ($medium)", large > medium)
            shot("large-tiles")

            // Favorites first: the last model, once a favorite, comes first.
            openLibrarySettings()
            if (!app.settings.bool(SettingKey.favoritesFirst)) compose.onNodeWithTag("setting.${SettingKey.favoritesFirst}").performScrollTo().performClick()
            compose.waitUntil(5_000) { app.settings.bool(SettingKey.favoritesFirst) }
            back(); back()
            val last = lib.models.value.last()
            compose.runOnIdle { lib.models.value.filter { it.favorite }.forEach { lib.toggleFavorite(it) } }
            compose.runOnIdle { lib.toggleFavorite(lib.models.value.first { it.id == last.id }) }
            compose.waitUntil(10_000) { lib.models.value.first().id == last.id }
            compose.onNodeWithTag("tab.models").performClick()
            waitTag("model.${last.name}")
            shot("favorites-first")

            // Back to the defaults.
            compose.runOnIdle {
                lib.toggleFavorite(lib.models.value.first { it.id == last.id })
                app.settings.set(SettingKey.favoritesFirst, false)
                app.settings.set(SettingKey.tileSize, "medium")
            }
        }
    }
}
