package com.printdeck.android

import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.MediaStore
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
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
 * The Android file picker, as a person would use it: a sliced 3MF in
 * Downloads is picked for Import in the library, for Choose a file in Prints,
 * and again from Choose another on the print screen. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class FilePickerTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val device get() = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
    private var n = 0
    private val fileName = "picker-cube.gcode.3mf"

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-picker-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }

    /** In the system picker: find the file, from Downloads if Recent doesn't show it, and pick it. */
    private fun pick() {
        assertTrue("the system file picker opened", device.wait(Until.hasObject(By.pkg(java.util.regex.Pattern.compile(".*documentsui.*"))), 20_000))
        var file = device.wait(Until.findObject(By.textContains("picker-cube")), 8_000)
        if (file == null) {
            device.findObject(By.desc("Show roots"))?.click()
            device.wait(Until.findObject(By.text("Downloads")), 5_000)?.click()
            file = device.wait(Until.findObject(By.textContains("picker-cube")), 10_000)
        }
        assertTrue("$fileName shows in the picker", file != null)
        file!!.click()
        device.waitForIdle()
    }

    @Test
    fun pickAFileThreeWays() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        var saved: Uri? = null
        try {
            ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
                waitTag("light.switch", 60_000)
                // A real sliced file from the demo printer's card, put in Downloads as a person would have it.
                val bytes = kotlinx.coroutines.runBlocking {
                    val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                    app.printer.downloadFile(f.name)
                }
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                    put(MediaStore.Downloads.RELATIVE_PATH, "Download/")
                }
                val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
                saved = uri
                app.contentResolver.openOutputStream(uri)!!.use { it.write(bytes) }

                // Library › Import.
                val before = app.library.models.value.size
                compose.onNodeWithTag("tab.models").performClick()
                waitTag("library.import")
                tap("library.import")
                pick()
                compose.waitUntil(60_000) { app.library.models.value.size == before + 1 }
                assertTrue(app.library.models.value.any { it.name.contains("picker-cube") })
                shot("imported")

                // Prints › Choose a file opens it to print.
                compose.onNodeWithTag("tab.prints").performClick()
                tap("prints.choose")
                pick()
                waitTag("print.start", 60_000)
                shot("print-screen")

                // Choose another, from the print screen.
                tap("print.another")
                pick()
                waitTag("print.start", 60_000)
            }
        } finally {
            saved?.let { runCatching { app.contentResolver.delete(it, null, null) } }
        }
    }
}
