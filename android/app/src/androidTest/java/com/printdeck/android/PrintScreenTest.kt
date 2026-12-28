package com.printdeck.android

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.ExperimentalTestApi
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
import com.printdeck.android.model.IncomingFile
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.p1s_ffi.NozzleMaterial
import uniffi.p1s_ffi.TrayFilamentSetting
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * The print screen's checks on the demo printer: the plate picker for a
 * two-plate file, View in 3D, the different-material mark, and a file sliced
 * for another nozzle size refused before anything is uploaded.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class PrintScreenTest {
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
        File(dir, "android-print2-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun hasText(t: String) = compose.onAllNodesWithText(t, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun waitText(text: String, ms: Long = 30_000) = compose.waitUntil(ms) { hasText(text) }
    private fun clearNote() { compose.runOnIdle { app.printer.dismissBanner() }; compose.waitForIdle() }
    private fun tapText(text: String) {
        clearNote(); val node = compose.onAllNodesWithText(text)[0]
        runCatching { node.performScrollTo() }; node.performClick(); compose.waitForIdle()
    }

    private fun sdFile(match: String): Pair<String, ByteArray> = kotlinx.coroutines.runBlocking {
        val f = app.printer.listFiles().first { !it.isDir && it.name.contains(match) }
        f.name to app.printer.downloadFile(f.name)
    }

    /** The same file with its plate copied as plate 2, as a slicer writes a two-plate project. */
    private fun twoPlates(bytes: ByteArray): ByteArray {
        val entries = linkedMapOf<String, ByteArray>()
        ZipInputStream(bytes.inputStream()).use { z -> while (true) { val e = z.nextEntry ?: break; entries[e.name] = z.readBytes() } }
        for ((k, v) in entries.toMap()) if (k.startsWith("Metadata/plate_1")) entries[k.replace("plate_1", "plate_2")] = v
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { z -> for ((k, v) in entries) { z.putNextEntry(ZipEntry(k)); z.write(v); z.closeEntry() } }
        return out.toByteArray()
    }

    @Test
    fun printScreenChecks() {
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) {
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }

            // Two plates: the picker shows both; picking plate 2 asks about plate 2.
            val (name, bytes) = sdFile("calibration-cube")
            app.incoming.open(IncomingFile("two-plates-" + name, twoPlates(bytes)))
            waitTag("print.start", 30_000)
            waitText("Plate 2")
            tapText("Plate 2")
            shot("plate-picker")
            compose.waitUntil(30_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasTestTag("print.start") and androidx.compose.ui.test.isEnabled()).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithTag("print.start").performClick()
            waitText("Print plate 2")
            shot("plate-2-confirm")
            tapText("Cancel")

            // View in 3D, then back to the print screen.
            compose.onNodeWithTag("print.view3d").performScrollTo().performClick()
            waitTag("viewer.screen", 30_000)
            shot("view-3d")
            compose.onAllNodesWithContentDescription("Done")[0].performClick()
            compose.waitUntil(10_000) { !has("viewer.screen") }

            // A real sliced file for the rest: it lists its filaments.
            val (cubes, cubesBytes) = sdFile("four-test-cubes")
            app.incoming.open(IncomingFile(cubes, cubesBytes))
            waitText("four-test-cubes")
            compose.waitUntil(30_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasTestTag("print.start") and androidx.compose.ui.test.isEnabled()).fetchSemanticsNodes().isNotEmpty()
            }

            // Different material: once matched, the slots change to PETG and the file wants PLA.
            val trays = app.printer.status.value?.ams?.flatMap { it.trays }.orEmpty().filter { it.loaded }
            if (trays.isNotEmpty()) {
                trays.forEach { t -> app.printer.perform("Filament") { it.setTrayFilament(TrayFilamentSetting(t.index, "GFG99", "PETG", t.colorHex ?: "FFFFFF", 230.toUShort(), 260.toUShort())) } }
                compose.waitUntil(30_000) { app.printer.status.value?.ams?.flatMap { it.trays }.orEmpty().filter { it.loaded }.all { it.material == "PETG" } }
                compose.waitUntil(30_000) { compose.onAllNodesWithContentDescription("Different material").fetchSemanticsNodes().isNotEmpty() }
                shot("different-material")
                trays.forEach { t -> app.printer.perform("Filament") { it.setTrayFilament(TrayFilamentSetting(t.index, t.filamentId ?: "GFL99", t.material ?: "PLA", t.colorHex ?: "FFFFFF", t.nozzleTempMin ?: 190.toUShort(), t.nozzleTempMax ?: 230.toUShort())) } }
                compose.waitUntil(30_000) { app.printer.status.value?.ams?.flatMap { it.trays }.orEmpty().filter { it.loaded }.map { it.material } == trays.map { it.material } }
            }

            // Wrong nozzle: the printer has 0.6 mm, the file was sliced for 0.4 mm. Refused, nothing uploaded.
            app.printer.perform("Nozzle setting") { it.setNozzle(0.6f, NozzleMaterial.HARDENED_STEEL) }
            compose.waitUntil(30_000) { app.printer.status.value?.nozzleDiameter?.toFloatOrNull()?.let { kotlin.math.abs(it - 0.6f) < 0.01f } == true }
            compose.onNodeWithTag("print.start").performClick()
            waitText("Print plate 1")
            tapText("Upload and print")
            waitText("mm nozzle", 30_000)
            shot("wrong-nozzle")
            compose.waitUntil(5_000) { app.printer.status.value?.jobActive == false }
            app.printer.perform("Nozzle setting") { it.setNozzle(0.4f, NozzleMaterial.HARDENED_STEEL) }
            compose.waitUntil(30_000) { app.printer.status.value?.nozzleDiameter?.toFloatOrNull()?.let { kotlin.math.abs(it - 0.4f) < 0.01f } == true }
        }
    }
}
