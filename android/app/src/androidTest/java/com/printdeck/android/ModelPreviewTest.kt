package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The 3D model preview of a saved model that's too big for the printer: the
 * "Bigger than the 256 mm build volume" warning.
 */
@RunWith(AndroidJUnit4::class)
class ModelPreviewTest {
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
        File(dir, "android-preview-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }

    /**
     * The demo's sliced calibration cube with its mesh stretched [k] times
     * across the bed: still a sliced file the library takes, but bigger than
     * the printer. Only the model's vertices change.
     */
    private fun stretched(src: ByteArray, k: Double): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        java.util.zip.ZipInputStream(src.inputStream()).use { zin ->
            java.util.zip.ZipOutputStream(out).use { zout ->
                while (true) {
                    val e = zin.nextEntry ?: break
                    var data = zin.readBytes()
                    if (e.name.endsWith(".model")) {
                        val text = String(data)
                        data = Regex("""(<vertex\s+x=")([-0-9.eE]+)(")""").replace(text) { m ->
                            m.groupValues[1] + (m.groupValues[2].toDouble() * k).toString() + m.groupValues[3]
                        }.toByteArray()
                    }
                    zout.putNextEntry(java.util.zip.ZipEntry(e.name)); zout.write(data); zout.closeEntry()
                }
            }
        }
        return out.toByteArray()
    }

    @Test
    fun overSizeWarning() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            val cube = kotlinx.coroutines.runBlocking {
                val f = app.printer.listFiles().first { !it.isDir && it.name.contains("calibration-cube") }
                app.printer.downloadFile(f.name)
            }
            val m = compose.runOnIdle { app.library.add(stretched(cube, 20.0), "Wide cube") }!!
            compose.onNodeWithTag("tab.models").performClick()
            waitTag("model.${m.name}", 20_000)
            clearNote()
            compose.onNodeWithTag("model.${m.name}").performScrollTo().performClick()
            waitTag("model.detail", 10_000)
            compose.onNodeWithTag("detail.view3d").performClick()
            waitTag("viewer.screen", 30_000)
            waitText("Bigger than the 256 mm build volume", 5_000)
            shot("over-size")
        }
    }
}
