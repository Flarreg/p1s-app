package com.printdeck.android

import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.provider.MediaStore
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
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The Playground's picture prints: a picture from Files made into a photo
 * lithophane (shown in grey first) and a quick image print, then Open in
 * Print reaches the print screen.
 */
@RunWith(AndroidJUnit4::class)
class PlaygroundPictureTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val device get() = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
    private val fileName = "picture-test-${System.currentTimeMillis() % 100000}.png"
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-picture-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasDesc(d: String) = compose.onAllNodesWithContentDescription(d, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tap(tag: String) { clearNote(); val node = compose.onNodeWithTag(tag); runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }
    private fun tapText(text: String) { clearNote(); val node = compose.onAllNodesWithText(text)[0]; runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle() }

    private fun pickFromFiles() {
        tapText("From Files")
        assertTrue("the system file picker opened", device.wait(Until.hasObject(By.pkg(java.util.regex.Pattern.compile(".*documentsui.*"))), 20_000))
        var file = device.wait(Until.findObject(By.textContains("picture-test")), 5_000)
        if (file == null) {
            runCatching { device.findObject(By.desc("Show roots"))?.click() }
            runCatching { device.wait(Until.findObject(By.text("Downloads")), 5_000)?.click() }
            file = device.wait(Until.findObject(By.textContains("picture-test")), 5_000)
        }
        if (file == null) {
            // Pictures show as a grid of thumbnails with no names; the list shows names.
            runCatching { (device.findObject(By.desc("List view")) ?: device.findObject(By.descContains("ist view")))?.click() }
            file = device.wait(Until.findObject(By.textContains("picture-test")), 10_000)
        }
        if (file == null) {
            // Recent images shows thumbnails only. The test's picture is the only image on the
            // emulator, so the first thumbnail is it.
            val thumb = java.util.regex.Pattern.compile(".*documentsui.*:id/(icon_thumb|item_root|thumbnail)")
            file = device.wait(Until.findObject(By.res(thumb)), 5_000)
            if (file != null) {
                var tapped = false
                repeat(5) {
                    if (!tapped) runCatching { device.wait(Until.findObject(By.res(thumb)), 3_000)!!.click(); tapped = true }
                        .onFailure { Thread.sleep(500) }
                }
                assertTrue("tapped the picture's thumbnail", tapped)
                device.waitForIdle()
                return
            }
        }
        assertTrue("$fileName shows in the picker", file != null)
        // The list can redraw while it loads, so look the file up again just before the tap.
        var tapped = false
        repeat(5) {
            if (!tapped) runCatching { device.wait(Until.findObject(By.textContains("picture-test")), 3_000)!!.click(); tapped = true }
                .onFailure { Thread.sleep(500) }
        }
        assertTrue("tapped $fileName", tapped)
        device.waitForIdle()
    }

    @Test
    fun lithophaneAndImagePrint() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        var saved: Uri? = null
        try {
            ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
                waitTag("light.switch", 60_000)
                compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
                // A picture with light and dark parts, in Downloads as a person would have it.
                val bmp = Bitmap.createBitmap(200, 150, Bitmap.Config.ARGB_8888)
                for (x in 0 until 200) for (y in 0 until 150) {
                    val v = if ((x / 25 + y / 25) % 2 == 0) 30 else 230
                    bmp.setPixel(x, y, Color.rgb(v, v, v))
                }
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "image/png")
                    put(MediaStore.Downloads.RELATIVE_PATH, "Download/")
                }
                val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
                saved = uri
                app.contentResolver.openOutputStream(uri)!!.use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }

                compose.onNodeWithTag("tab.controls").performClick()
                waitTag("controls.playground")
                tap("controls.playground")
                waitTag("playground.screen")

                // Photo lithophane: the photo in grey, then the print made on the phone.
                tap("playground.lithophane")
                waitTag("tool.lithophane")
                pickFromFiles()
                compose.waitUntil(30_000) { hasDesc("The photo in gray") }
                tap("make.print")
                waitTag("made.open", 120_000)
                shot("lithophane")
                compose.onAllNodesWithContentDescription("Back").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
                waitTag("playground.screen", 10_000)

                // Quick image print, then Open in Print.
                tap("playground.image_print")
                waitTag("tool.image_print")
                pickFromFiles()
                compose.waitUntil(30_000) { hasDesc("The picture in gray") }
                tap("make.print")
                waitTag("made.open", 120_000)
                shot("image-print")
                tap("made.open")
                waitTag("print.start", 60_000)
                shot("opened-in-print")
            }
        } finally {
            saved?.let { app.contentResolver.delete(it, null, null) }
        }
    }
}
