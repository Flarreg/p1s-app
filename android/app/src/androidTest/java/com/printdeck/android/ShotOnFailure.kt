package com.printdeck.android

import android.graphics.Bitmap
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import java.io.File

/** A picture of the screen when a test fails, so the results show what it was looking at. */
class ShotOnFailure : TestWatcher() {
    private var name = "test"
    override fun starting(description: Description) { name = description.testClass.simpleName }
    fun take() {
        val app = ApplicationProvider.getApplicationContext<PrintDeckApp>()
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-failed-dark-99-$name.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}

/** Like use, but takes the failure picture while the app is still on screen. */
fun <A : android.app.Activity, T> ActivityScenario<A>.useShot(shot: ShotOnFailure, block: (ActivityScenario<A>) -> T): T = use {
    try { block(it) } catch (t: Throwable) { runCatching { shot.take() }; throw t }
}
