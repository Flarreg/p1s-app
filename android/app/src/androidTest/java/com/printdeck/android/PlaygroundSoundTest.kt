package com.printdeck.android

import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.MediaStore
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.performTouchInput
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
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The Playground's moving tools on the demo printer: the shake test (rattle
 * finder) with "It rattles at this speed", motor music from a MIDI file picked
 * in the system picker, and the speed run. Each asks first and Stop ends it.
 */
@RunWith(AndroidJUnit4::class)
class PlaygroundSoundTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val device get() = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
    private val fileName = "tune-test-${System.currentTimeMillis() % 100000}.mid"
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-sound-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun tapText(text: String) { clearNote(); val node = compose.onAllNodesWithText(text)[0]; runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun lastText(t: String) = compose.onAllNodesWithText(t).let { it[it.fetchSemanticsNodes().size - 1] }
    private fun startAndConfirm() {
        tap("playground.start")
        waitText("Keep hands out of the printer", 5_000)
        lastText("Start").performClick()
        waitTag("playground.stop", 20_000)
    }
    /** From a tool back to the Playground's list of tools. */
    private fun toTools() {
        clearNote()
        compose.onAllNodesWithContentDescription("Back").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
        waitTag("playground.screen", 10_000)
    }
    private fun stop() { tap("playground.stop"); compose.waitUntil(30_000) { !has("playground.stop") } }

    /** C, E and G, a quarter note each: a format 0 MIDI file. */
    private fun midi(): ByteArray {
        val track = mutableListOf<Int>()
        for (note in listOf(0x3C, 0x40, 0x43)) track += listOf(0x00, 0x90, note, 0x50, 0x60, 0x80, note, 0x40)
        track += listOf(0x00, 0xFF, 0x2F, 0x00)
        val head = listOf(0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 0x60)
        val len = track.size
        val tr = listOf(0x4D, 0x54, 0x72, 0x6B, (len shr 24) and 0xFF, (len shr 16) and 0xFF, (len shr 8) and 0xFF, len and 0xFF)
        return (head + tr + track).map { it.toByte() }.toByteArray()
    }

    @Test
    fun shakeMusicSpeed() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        var saved: Uri? = null
        try {
            ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
                waitTag("light.switch", 60_000)
                compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
                compose.onNodeWithTag("tab.controls").performClick()
                waitTag("controls.playground")
                tap("controls.playground")
                waitTag("playground.screen")

                // The shake test: mark a speed while it runs.
                tap("playground.shake")
                waitTag("tool.shake")
                if (!app.printer.homed.value) { tap("playground.home"); compose.waitUntil(90_000) { app.printer.homed.value } }
                startAndConfirm()
                waitText("It rattles at this speed", 20_000)
                tapText("It rattles at this speed")
                waitText("Rattled at", 5_000)
                assertTrue(hasText(" Hz"))
                shot("shake")
                stop()
                tapText("Clear")
                compose.waitUntil(5_000) { !hasText("Rattled at") }

                // Motor music from a MIDI file in Downloads.
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "audio/midi")
                    put(MediaStore.Downloads.RELATIVE_PATH, "Download/")
                }
                val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
                saved = uri
                app.contentResolver.openOutputStream(uri)!!.use { it.write(midi()) }
                toTools()
                tap("playground.music")
                waitTag("tool.music")
                tapText("Choose a music file")
                assertTrue("the system file picker opened", device.wait(Until.hasObject(By.pkg(java.util.regex.Pattern.compile(".*documentsui.*"))), 20_000))
                var file = device.wait(Until.findObject(By.textContains("tune-test")), 8_000)
                if (file == null) {
                    device.findObject(By.desc("Show roots"))?.click()
                    device.wait(Until.findObject(By.text("Downloads")), 5_000)?.click()
                    file = device.wait(Until.findObject(By.textContains("tune-test")), 10_000)
                }
                assertTrue("$fileName shows in the picker", file != null)
                file!!.click()
                device.waitForIdle()
                waitText("Preview", 30_000)
                waitText("Play on the motors", 5_000)
                shot("tune")
                if (!app.printer.homed.value) { tap("playground.home"); compose.waitUntil(90_000) { app.printer.homed.value } }
                startAndConfirm()
                stop()

                // Two-dial sketch: off until switched on, then a turn of a dial moves the toolhead.
                toTools()
                tap("playground.etch")
                waitTag("tool.etch")
                if (!app.printer.homed.value) { tap("playground.home"); compose.waitUntil(90_000) { app.printer.homed.value } }
                tap("etch.arm")
                val movedAt = (app.printer.commandStates.value["move"] as? com.printdeck.android.model.PrinterModel.CommandState.Confirmed)?.at ?: 0L
                compose.onNodeWithTag("etch.dial.x").performTouchInput {
                    // A quarter turn clockwise around the dial's middle: about 9 mm.
                    val c = center; val r = width * 0.35f
                    down(Offset(c.x, c.y - r))
                    for (i in 1..18) {
                        val a = Math.toRadians(-90.0 + i * 5.0)
                        moveTo(Offset(c.x + r * Math.cos(a).toFloat(), c.y + r * Math.sin(a).toFloat()))
                    }
                    up()
                }
                compose.waitUntil(30_000) {
                    ((app.printer.commandStates.value["move"] as? com.printdeck.android.model.PrinterModel.CommandState.Confirmed)?.at ?: 0L) > movedAt
                }
                shot("dials")

                // The speed run.
                toTools()
                tap("playground.speed")
                waitTag("tool.speed")
                if (!app.printer.homed.value) { tap("playground.home"); compose.waitUntil(90_000) { app.printer.homed.value } }
                startAndConfirm()
                shot("speed-run")
                stop()
            }
        } finally {
            saved?.let { app.contentResolver.delete(it, null, null) }
        }
    }
}
