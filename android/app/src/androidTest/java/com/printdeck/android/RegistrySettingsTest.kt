package com.printdeck.android

import android.content.Intent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.click
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.isPopup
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
import com.printdeck.android.model.Kind
import com.printdeck.android.model.Settings
import com.printdeck.android.ui.settings.SettingsPage
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Every setting in the registry, the same list the iPad's SettingsRegistry
 * has: each is changed from its own row (switch, choice or − and +), asks
 * first where it's risky, and goes back with Reset to default.
 */
@RunWith(AndroidJUnit4::class)
class RegistrySettingsTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()

    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun value(key: String, k: Kind): Any = when (k) {
        is Kind.Toggle -> app.settings.bool(key)
        is Kind.Choice -> app.settings.string(key)
        is Kind.Number -> app.settings.double(key)
    }

    @Test
    fun everyRegistrySetting() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            val done = mutableListOf<String>()
            for ((page, defs) in Settings.all.groupBy { it.page }) {
                compose.onNodeWithTag("tab.more").performClick()
                compose.runOnIdle { app.openPage.value = "settings:${SettingsPage.valueOf(page.name).name}" }
                waitTag("settings.open.${page.name}", 20_000)
                for (def in defs) {
                    def.requires?.let { r -> compose.runOnIdle { app.settings.set(r, true) } }
                    val tag = "setting.${def.key}"
                    // Advanced rows sit under the page's Advanced fold, closed at first.
                    if (def.advanced && !has(tag)) {
                        clearNote()
                        runCatching { lastText("Advanced").performScrollTo() }
                        lastText("Advanced").performClick(); compose.waitForIdle()
                    }
                    waitTag(tag, 10_000)
                    clearNote()
                    val before = value(def.key, def.kind)
                    when (val k = def.kind) {
                        is Kind.Toggle -> {
                            // The right end of the row, where the switch is: the middle can be the (i) button.
                            compose.onNodeWithTag(tag).performScrollTo().performTouchInput { click(Offset(width - 60f, height / 2f)) }
                            compose.waitForIdle()
                            val ask = "Change ${def.title.lowercase()}"
                            if (compose.onAllNodesWithText(ask).fetchSemanticsNodes().isNotEmpty()) lastText(ask).performClick()
                        }
                        is Kind.Choice -> {
                            def.requires?.let { r -> compose.waitUntil(5_000) { app.settings.bool(r) } }
                            val button = "$tag.choice"
                            compose.onNodeWithTag(tag).performScrollTo()
                            compose.waitUntil(5_000) { runCatching { compose.onNodeWithTag(button).assertIsEnabled() }.isSuccess }
                            compose.onNodeWithTag(button).performClick()
                            compose.waitForIdle()
                            val other = k.options.first { it.first != before }.first
                            waitTag("$tag.option.$other", 5_000)
                            compose.onNodeWithTag("$tag.option.$other").performClick()
                        }
                        is Kind.Number -> {
                            compose.onNodeWithTag(tag).performScrollTo()
                            val plus = compose.onAllNodes(hasText("+") and hasAnyAncestor(hasTestTag(tag)) and isEnabled())
                            val minus = compose.onAllNodes(hasText("−") and hasAnyAncestor(hasTestTag(tag)) and isEnabled())
                            if (plus.fetchSemanticsNodes().isNotEmpty()) plus[0].performClick() else minus[0].performClick()
                        }
                    }
                    compose.waitUntil(5_000) { value(def.key, def.kind) != before }
                    // Reset to default from the row's long press.
                    compose.onNodeWithTag(tag).performScrollTo().performTouchInput { longClick(Offset(24f, height / 2f)) }   // on the title, not the (i)
                    compose.waitForIdle()
                    lastText("Reset to default").performClick()
                    compose.waitUntil(5_000) { app.settings.isDefault(def) }
                    def.requires?.let { r -> compose.runOnIdle { Settings.def(r)?.let { app.settings.reset(listOf(it)) } } }
                    done += def.key
                }
                back(); back()
                compose.runOnIdle { app.openPage.value = null }
            }
            assertTrue("every setting changed and reset: ${done.size} of ${Settings.all.size}", done.size == Settings.all.size)
        }
    }
}
