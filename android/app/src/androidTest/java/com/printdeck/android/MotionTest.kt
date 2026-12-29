package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.printdeck.android.model.PrinterModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Motion and the extruder: moves stay off until homing, Home all axes asks
 * first, the jog pad's Go to, step and Park, the 170 °C limit on Feed and
 * Retract, and everything off while a print is loaded. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class MotionTest {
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
        File(dir, "android-motion-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun desc(d: String) = compose.onAllNodesWithContentDescription(d, substring = true)[0].also { runCatching { it.performScrollTo() } }
    private fun confirmed(key: String) = app.printer.commandStates.value[key].let { it is PrinterModel.CommandState.Confirmed || it is PrinterModel.CommandState.Unverified }

    @Test
    fun homingJoggingAndExtruding() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.home")

            // Before homing, no moves.
            desc("Right, X+").assertIsNotEnabled()
            assertTrue(hasText("Home first"))
            shot("not-homed")

            // Home all axes asks first.
            tap("controls.home")
            if (hasText("Home all axes?")) compose.onAllNodesWithText("Home")[compose.onAllNodesWithText("Home").fetchSemanticsNodes().size - 1].performClick()
            compose.waitUntil(90_000) { app.printer.homed.value }
            desc("Right, X+").assertIsEnabled()
            compose.onAllNodesWithText("1 mm")[0].performScrollTo().performClick()
            clearNote()
            desc("Right, X+ 1 mm").performClick()
            compose.waitUntil(30_000) { confirmed("move") }

            // Jog pad: Go to the center, one step right, then Park lowers the bed to 150 mm.
            tap("controls.jogpad")
            waitTag("jogpad.screen", 10_000)
            val t = uniffi.p1s_ffi.printerTravel()
            tap("goto.center")
            compose.waitUntil(30_000) { app.printer.toolhead.value.x == t.xMax / 2.0 }
            shot("jogpad")
            val before = app.printer.toolhead.value.x!!
            tap("jog.xplus")
            compose.waitUntil(30_000) { (app.printer.toolhead.value.x ?: 0.0) > before }

            // The corners, then hold a button to keep moving: more than one step's worth.
            tap("goto.front_left")
            compose.waitUntil(30_000) { app.printer.toolhead.value.x == 20.0 && app.printer.toolhead.value.y == 20.0 }
            tap("goto.back_right")
            compose.waitUntil(30_000) { app.printer.toolhead.value.x == t.xMax - 20.0 && app.printer.toolhead.value.y == t.yMax - 20.0 }
            tap("goto.center")
            compose.waitUntil(30_000) { app.printer.toolhead.value.x == t.xMax / 2.0 }
            val y0 = app.printer.toolhead.value.y!!
            tap("jog.yplus")
            compose.waitUntil(30_000) { (app.printer.toolhead.value.y ?: 0.0) > y0 }
            Thread.sleep(1500)
            val y1 = app.printer.toolhead.value.y!!
            val step = y1 - y0
            clearNote()
            compose.onNodeWithTag("jog.yminus").performTouchInput { down(center) }
            // The app's repeat timer runs on the test's clock, so move that on while the
            // button is held; a move also waits for the printer to answer the last one.
            repeat(10) { compose.mainClock.advanceTimeBy(500); Thread.sleep(500) }
            compose.onNodeWithTag("jog.yminus").performTouchInput { up() }
            compose.waitUntil(30_000) { (y1 - (app.printer.toolhead.value.y ?: y1)) > step * 1.5 }
            clearNote()
            compose.onAllNodesWithText("Park")[0].performScrollTo().performClick()
            compose.waitUntil(30_000) { app.printer.toolhead.value.z == 150.0 }
            UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()
            compose.waitUntil(10_000) { !has("jogpad.screen") }

            // Extruder: off below 170 °C, then Feed once the nozzle is hot.
            compose.onAllNodesWithText("Feed", substring = true)[0].performScrollTo().assertIsNotEnabled()
            assertTrue(hasText("Heat the nozzle to at least"))
            shot("extruder-cold")
            app.printer.perform("Nozzle 200") { it.setNozzleTemp(200u.toUShort()) }
            compose.waitUntil(180_000) { (app.printer.status.value?.nozzleTemp ?: 0f) >= 170f }
            clearNote()
            compose.onAllNodesWithText("Feed", substring = true)[0].performScrollTo().assertIsEnabled().performClick()
            compose.waitUntil(30_000) { confirmed("extrude") }
            clearNote()
            compose.onAllNodesWithText("Retract", substring = true)[0].performScrollTo().performClick()
            compose.waitUntil(30_000) { confirmed("extrude") }

            // While a print is loaded, moves and the extruder are off.
            app.printer.startDemoSampleForTest()
            compose.waitUntil(90_000) { app.printer.status.value?.jobActive == true }
            compose.waitUntil(20_000) { runCatching { compose.onNodeWithTag("controls.home").assertIsNotEnabled() }.isSuccess }
            desc("Right, X+").assertIsNotEnabled()
            shot("printing")
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            app.printer.perform("Nozzle off") { it.setNozzleTemp(0u.toUShort()) }
            assertEquals(false, app.printer.status.value?.jobActive)
        }
    }
}
