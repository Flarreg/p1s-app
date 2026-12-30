package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.geometry.Offset
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The screens beyond printing, each used on the demo printer and checked
 * against what the printer then reports: Device (filament editor, the
 * printer's checks), timelapses with MP4 export, maintenance, firmware,
 * camera, and the Prints and Models tabs. Nothing here talks to a real
 * printer or to any website.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class ScreensTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(800)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-screens-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitTag(tag: String, ms: Long = 30_000) =
        // A look while the screen is mid-layout can throw; that look just counts as not yet.
        compose.waitUntil(ms) { runCatching { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }.getOrDefault(false) }

    private fun waitText(text: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { runCatching { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }.getOrDefault(false) }

    private fun tap(tag: String) { clearNote(); compose.onNodeWithTag(tag).performScrollTo().performClick() }
    private fun tapText(text: String) { clearNote(); compose.onAllNodesWithText(text)[0].performScrollTo().performClick() }
    /** The note at the bottom (after Mark as done, a switch, a send) covers the last rows of a page for up to 10 s. */
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun back() { compose.onAllNodesWithContentDescription("Back")[0].performClick(); compose.waitForIdle() }

    @Test
    fun everyScreenOnTheDemoPrinter() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Device: the AMS as the printer reports it.
            compose.onNodeWithTag("tab.more").performClick()
            tap("more.device")
            waitTag("device.screen")
            waitTag("device.slot.0")
            shot("device")

            // Set filament on slot 1 to Generic PETG: the printer reports it back.
            compose.onNodeWithTag("device.slot.0").performScrollTo().performClick()
            waitText("Set filament")
            compose.onAllNodesWithText("Set filament…")[0].performClick()
            waitTag("filament.editor")
            shot("filament-editor")
            compose.onNodeWithTag("filament.preset").performClick()
            compose.onAllNodesWithText("Generic PETG")[0].performClick()
            compose.onNodeWithTag("filament.save").performClick()
            compose.waitUntil(30_000) { app.printer.status.value?.ams?.firstOrNull()?.trays?.firstOrNull()?.material == "PETG" }

            // The printer's spaghetti check: the switch follows the printer's report.
            val before = app.printer.status.value?.spaghettiDetection
            if (before != null) {
                tap("device.spaghetti")
                compose.waitUntil(30_000) { app.printer.status.value?.spaghettiDetection == !before }
            }
            // Calibration is off while a print is loaded, as on the iPad.
            compose.onNodeWithTag("device.calibrate").performScrollTo()
            val canCalibrate = compose.onAllNodes(hasTestTag("device.calibrate") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
            if (canCalibrate) {
                clearNote()
                tap("device.calibrate")
                waitText("Start calibration?")
                shot("calibrate-confirm")
                compose.onAllNodesWithText("Cancel")[0].performClick()
            }

            // Timelapses: list, download and play one, then make an MP4 of it.
            tapText("Timelapses")
            waitTag("timelapse.list")
            waitText(".avi", 60_000)
            shot("timelapses")
            compose.onAllNodesWithText(".avi", substring = true)[0].performClick()
            waitTag("timelapse.player")
            waitText("frames,", 120_000)
            shot("timelapse-player")
            tap("timelapse.export")
            waitText("Share the MP4", 180_000)
            val mp4 = File(app.cacheDir, "shared").listFiles().orEmpty().firstOrNull { it.name.endsWith(".mp4") }
            assertNotNull("The MP4 should be written", mp4)
            assertTrue("The MP4 should hold video, not an empty file", mp4!!.length() > 10_000)
            back(); back()

            // Maintenance: mark one task done.
            waitTag("device.screen")
            tapText("Maintenance")
            waitTag("maintenance.screen")
            tap("maintenance.rods")
            tap("maintenance.done.rods")
            compose.waitUntil(5_000) { app.maintenance.items.value.first { it.id == "rods" }.doneOn != null }
            shot("maintenance")
            back()

            // Firmware: the versions the printer reports.
            waitTag("device.screen")
            tapText("Firmware")
            waitTag("firmware.screen")
            waitText("Printer firmware", 30_000)
            shot("firmware")
            back()
            back()

            // Camera: a picture arrives.
            tap("more.camera")
            waitTag("camera.screen")
            if (compose.onAllNodesWithTag("camera.start").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("camera.start").performClick()
            compose.waitUntil(60_000) { app.printer.cameraFrame.value != null }
            shot("camera")
            back()

            // Settings, Appearance page.
            tap("more.settings")
            waitText("Appearance")
            shot("settings")
            tapText("Appearance and layout")
            waitText("Units")
            tapText("Appearance")
            waitText("Accent")
            shot("settings-appearance")
            // Page, then the group, then the Settings list.
            back(); back(); back()

            // Prints: queue, history, SD card.
            compose.onNodeWithTag("tab.prints").performClick()
            for (i in 0..2) {
                compose.onNodeWithTag("prints.tab.$i").performClick()
                shot("prints-$i")
            }
            compose.waitUntil(30_000) { compose.onAllNodesWithText(".3mf", substring = true).fetchSemanticsNodes().isNotEmpty() }

            // Models: the library.
            compose.onNodeWithTag("tab.models").performClick()
            compose.onNodeWithTag("models.tab.0").performClick()
            shot("library")

            // Playground: home, trace a spirograph in the air and stop it, then make a drawing print.
            compose.onNodeWithTag("tab.controls").performClick()
            waitTag("controls.playground")
            tap("controls.playground")
            waitTag("playground.screen")
            shot("playground")
            tap("playground.spiro")
            waitTag("tool.spiro")
            if (!app.printer.homed.value) {
                tap("playground.home")
                compose.waitUntil(60_000) { app.printer.homed.value }
            }
            tap("playground.start")
            waitText("Start")
            compose.onAllNodesWithText("Start")[0].performClick()
            waitTag("playground.stop", 30_000)
            shot("playground-running")
            compose.onNodeWithTag("playground.stop").performClick()
            compose.waitUntil(15_000) { compose.onAllNodesWithTag("playground.stop").fetchSemanticsNodes().isEmpty() }
            back()
            tap("playground.draw_print")
            waitTag("drawprint.bed")
            compose.onNodeWithTag("drawprint.bed").performScrollTo().performTouchInput {
                swipe(Offset(width * 0.2f, height * 0.3f), Offset(width * 0.8f, height * 0.7f), 500)
            }
            tap("make.print")
            waitTag("made.open", 60_000)
            shot("playground-made")
            tap("made.open")
            waitTag("print.start", 60_000)
            app.incoming.clear()
            waitTag("tab.printer")

            // PC server: the pairing dialog checks the code here before anything is sent.
            app.openPage.value = "settings:PC_SERVER"
            waitTag("pc.pair")
            shot("pc-server")
            tap("pc.pair")
            waitTag("pc.pairDialog")
            compose.onNodeWithTag("pc.code").performTextInput("AAAAA-AAAAA-AAAAA-AAAAA")
            compose.onNodeWithTag("pc.pairGo").performClick()
            waitTag("pc.error", 15_000)
            shot("pc-pair-error")
            compose.onAllNodesWithText("Cancel")[0].performClick()
            back()

            // Search everything: find a Settings page and open it.
            compose.onNodeWithTag("tab.printer").performClick()
            compose.onNodeWithTag("open.search").performClick()
            waitTag("search.field")
            compose.onNodeWithTag("search.field").performTextInput("maint")
            waitTag("search.go:maintenance")
            shot("search")
            compose.onNodeWithTag("search.go:maintenance").performClick()
            waitTag("maintenance.screen")
            back(); back()

            // Failure detection: a demo print turned to spaghetti raises the full-screen alert.
            compose.onNodeWithTag("tab.printer").performClick()
            app.printer.startDemoSampleForTest()
            compose.waitUntil(90_000) { app.printer.status.value?.state == uniffi.p1s_ffi.JobState.PRINTING }
            compose.waitUntil(60_000) { app.printer.watchVerdict.value != null }
            waitTag("watch.panel", 30_000)
            app.printer.trigger(uniffi.p1s_ffi.DemoEvent.SPAGHETTI)
            waitTag("watch.alert", 120_000)
            shot("failure-alert")
            // Spaghetti can show as more than one finding (strands, a part moved); ignore each.
            repeat(4) {
                if (compose.onAllNodesWithTag("watch.ignore").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("watch.ignore").performClick()
                compose.waitForIdle()
                runCatching { compose.waitUntil(8_000) { app.printer.watchAlert.value == null } }
            }
            compose.waitUntil(10_000) { app.printer.watchAlert.value == null }
            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
        }
    }
}
