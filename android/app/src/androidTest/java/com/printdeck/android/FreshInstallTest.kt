package com.printdeck.android

import android.content.Intent
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * What someone sees on a fresh install: setup, then the real "Try the demo
 * printer" button. The workflow clears the app's data before this runs.
 * (On Dec 26 the button failed every time: the screen that started the demo
 * went away as the demo started, and its cancellation was shown as an error.)
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class FreshInstallTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()

    @Test
    fun tryTheDemoPrinterButtonOpensTheDashboard() {
        val intent = Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use {
            compose.waitUntil(30_000) { compose.onAllNodesWithTag("setup.demo").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("setup.demo").performScrollTo().performClick()
            // The Dashboard's light switch only shows once the demo printer reports.
            val reached = runCatching {
                compose.waitUntil(60_000) { compose.onAllNodesWithTag("light.switch").fetchSemanticsNodes().isNotEmpty() }
            }.isSuccess
            val banner = app.printer.banner.value
            assertNull("An error was shown: ${banner?.text}", banner?.takeIf { it.isError })
            assertTrue("The demo printer never reached the Dashboard", reached)
            assertTrue(app.prefs.demoActive)
        }
    }
}
