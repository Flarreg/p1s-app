package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeDown
import androidx.compose.ui.test.swipeUp
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.DemoCondition
import java.io.File

/**
 * Pictures of every screen on the demo printer, in dark mode, at the size the
 * emulator is set to: "main" (the Razr open) or "cover" (folded). The
 * workflow pulls them off the emulator. Nothing here talks to a real printer.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class TourTest {
    @get:Rule val compose = createEmptyComposeRule()

    private val size = InstrumentationRegistry.getArguments().getString("size") ?: "main"
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(800)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-$size-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitTag(tag: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }

    private fun waitText(text: String, ms: Long = 30_000) =
        compose.waitUntil(ms) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun tour() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use {
            if (size == "cover") coverTour() else mainTour()
        }
    }

    private fun mainTour() {
        waitTag("light.switch", 60_000)
        shot("dashboard")
        compose.onNodeWithTag("dashboard.scroll").performTouchInput { swipeUp(durationMillis = 600) }
        shot("dashboard-lower")
        compose.onNodeWithTag("dashboard.scroll").performTouchInput { swipeDown(durationMillis = 300) }

        compose.onNodeWithTag("tab.controls").performClick()
        waitText("Heaters")
        shot("controls")
        compose.onNodeWithTag("controls.scroll").performTouchInput { swipeUp(durationMillis = 600) }
        shot("controls-lower")

        compose.onNodeWithTag("tab.more").performClick()
        waitText("Appearance")
        shot("more")

        // The Prints tab and the printer's SD card.
        compose.onNodeWithTag("tab.prints").performClick()
        compose.onNodeWithTag("prints.tab.2").performClick()
        waitText(".3mf", 60_000)
        shot("prints")

        // A critical problem: printing goes through the three-step warning.
        app.printer.setDemoConditionForTest(DemoCondition.FATAL_ERROR, true)
        val critical = runCatching {
            compose.waitUntil(30_000) { app.alerts.current.value.any { it.level == uniffi.p1s_ffi.AlertLevel.CRITICAL } }
        }.isSuccess
        if (critical) {
            // A new critical problem pops up full screen, with the printer's controls on it.
            waitTag("critical.popup", 30_000)
            shot("critical-popup")
            compose.onNodeWithTag("critical.close").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("critical.popup").fetchSemanticsNodes().isEmpty() }
            openSample()
            waitTag("print.start", 30_000)
            compose.onNodeWithTag("print.start").performClick()
            compose.onAllNodesWithText("Upload and print")[0].performClick()
            waitTag("gate.critical")
            shot("gate-step1")
            compose.onNodeWithTag("gate.next").performClick()
            Thread.sleep(500)
            shot("gate-step2")
            Thread.sleep(3500)
            compose.onNodeWithTag("gate.next").performClick()
            Thread.sleep(500)
            shot("gate-step3")
            compose.onAllNodesWithText("Don't print")[0].performClick()
            compose.waitUntil(10_000) { app.alerts.gate.value == null }
            app.incoming.clear()
        }
        app.printer.setDemoConditionForTest(DemoCondition.FATAL_ERROR, false)
        compose.waitUntil(30_000) { app.alerts.current.value.none { it.level == uniffi.p1s_ffi.AlertLevel.CRITICAL } }

        // Printing a file from start to finish: open it, check it, upload, print.
        openSample()
        waitTag("print.start", 30_000)
        Thread.sleep(1500)
        shot("print-screen")
        compose.onNodeWithTag("print.start").performClick()
        waitText("Upload and print")
        shot("print-confirm")
        compose.onAllNodesWithText("Upload and print")[0].performClick()
        waitTag("job.pause", 90_000)
        Thread.sleep(3000)
        shot("printing")

        app.printer.setDemoConditionForTest(DemoCondition.HOTEND_FAN_STOPPED, true)
        compose.waitUntil(30_000) { app.alerts.current.value.isNotEmpty() }
        waitTag("critical.popup", 30_000)
        shot("critical")
        app.printer.setDemoConditionForTest(DemoCondition.HOTEND_FAN_STOPPED, false)
        // The warning closes by itself once the printer stops reporting the problem.
        compose.waitUntil(30_000) { compose.onAllNodesWithTag("critical.popup").fetchSemanticsNodes().isEmpty() }

        compose.onNodeWithTag("job.stop").performClick()
        waitText("Stop this print?")
        shot("stop-confirm")
        compose.onAllNodesWithText("Stop print")[0].performClick()
        waitTag("dashboard.startPrint", 60_000)

        // Setup, as someone opening the app for the first time sees it.
        app.printer.leaveDemoPrinter()
        waitTag("setup.demo")
        shot("setup")
    }

    /** Reads one of the demo printer's sample files off its SD card and opens the print screen with it. */
    private fun openSample() {
        val bytesAndName = kotlinx.coroutines.runBlocking {
            val f = app.printer.listFiles().first { !it.isDir && it.name.endsWith(".3mf", ignoreCase = true) }
            f.name to app.printer.downloadFile(f.name)
        }
        app.incoming.open(com.printdeck.android.model.IncomingFile(bytesAndName.first, bytesAndName.second))
    }

    private fun coverTour() {
        waitTag("cover", 60_000)
        waitText("Light")
        shot("cover-idle")
        app.printer.startDemoSampleForTest()
        waitText("left", 60_000)
        Thread.sleep(3000)
        shot("cover-printing")
        app.printer.setDemoConditionForTest(DemoCondition.HOTEND_FAN_STOPPED, true)
        compose.waitUntil(30_000) { app.alerts.current.value.isNotEmpty() }
        shot("cover-critical")
        app.printer.setDemoConditionForTest(DemoCondition.HOTEND_FAN_STOPPED, false)
    }
}
