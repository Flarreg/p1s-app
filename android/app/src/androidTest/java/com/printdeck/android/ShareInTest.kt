package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.core.content.FileProvider
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * A sliced file shared into the app from another app (Android's Share sheet,
 * the iPad's drop to print) opens on the print screen, ready to check.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class ShareInTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-share-dark-01-$name.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun sharedFileOpensToPrint() {
        // First start the demo printer and take one of its files, as another app would hold it.
        val start = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val file = ActivityScenario.launch<MainActivity>(start).useShot(failShot) {
            waitTag("light.switch", 60_000)
            val (name, bytes) = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                f.name to app.printer.downloadFile(f.name)
            }
            File(File(app.cacheDir, "cad-export").apply { mkdirs() }, "shared-$name").apply { writeBytes(bytes) }
        }

        val uri = FileProvider.getUriForFile(app, "${app.packageName}.files", file)
        val share = Intent(app, MainActivity::class.java).setAction(Intent.ACTION_SEND).setType("model/3mf")
            .putExtra(Intent.EXTRA_STREAM, uri).putExtra("demo", true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        ActivityScenario.launch<MainActivity>(share).useShot(failShot) {
            waitTag("print.start", 60_000)
            compose.waitUntil(30_000) { compose.onAllNodesWithText("calibration", substring = true, ignoreCase = true).fetchSemanticsNodes().isNotEmpty() }
            shot("shared-file")
        }

        // Opened from a file manager (Open with PrintDeck): the same print screen.
        val view = Intent(app, MainActivity::class.java).setAction(Intent.ACTION_VIEW).setDataAndType(uri, "model/3mf")
            .putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        ActivityScenario.launch<MainActivity>(view).useShot(failShot) {
            waitTag("print.start", 60_000)
            compose.waitUntil(30_000) { compose.onAllNodesWithText("calibration", substring = true, ignoreCase = true).fetchSemanticsNodes().isNotEmpty() }
        }
    }
}
