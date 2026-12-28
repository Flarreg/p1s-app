package com.printdeck.android

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.printdeck.android.model.PrintNotifier
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Both notifications: "Print may be failing" when failure detection raises an
 * alert, and the due-to-finish reminder set when the app goes away mid-print
 * and cancelled when it comes back. Demo printer only.
 */
@RunWith(AndroidJUnit4::class)
class NotificationsTest {
    @get:Rule val compose = createEmptyComposeRule()
    @get:Rule val failShot = ShotOnFailure()
    private val app get() = ApplicationProvider.getApplicationContext<PrintDeckApp>()
    private val auto get() = InstrumentationRegistry.getInstrumentation().uiAutomation
    private var n = 0

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700)
        n += 1
        val bmp: Bitmap = auto.takeScreenshot() ?: return
        val dir = File(app.filesDir, "shots").apply { mkdirs() }
        File(dir, "android-notify-dark-%02d-$name.png".format(n)).outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    private fun has(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun waitTag(tag: String, ms: Long = 30_000) = compose.waitUntil(ms) { has(tag) }
    private fun shell(cmd: String): String =
        auto.executeShellCommand(cmd).let { pfd -> android.os.ParcelFileDescriptor.AutoCloseInputStream(pfd).use { it.readBytes().decodeToString() } }
    // The app's own record of the alarm it set; the system's alarm list is logged beside it.
    private fun alarmSet(): Boolean {
        val set = PrintNotifier.scheduledFor != null
        if (set) android.util.Log.i("NotificationsTest", shell("dumpsys alarm").lines().filter { "printdeck" in it }.take(6).joinToString("\n"))
        return set
    }
    private fun nm() = app.getSystemService(NotificationManager::class.java)!!

    @Test
    fun failureAndDueNotifications() {
        auto.grantRuntimePermission(app.packageName, Manifest.permission.POST_NOTIFICATIONS)
        val intent = Intent(app, MainActivity::class.java).putExtra("demo", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).useShot(failShot) { scenario ->
            waitTag("light.switch", 60_000)
            compose.waitUntil(60_000) { app.printer.status.value?.hasData == true }
            assertTrue("notifications allowed", PrintNotifier.isAllowed(app))

            // Settings › Alerts and banners: turn on the due-to-finish reminder.
            compose.onNodeWithTag("tab.more").performClick()
            compose.runOnIdle { app.openPage.value = "settings:ALERTS" }
            waitTag("settings.open.ALERTS", 20_000)
            if (!app.prefs.notifyWhenDue) compose.onNodeWithTag("pref.pref.notify.due").performScrollTo().performClick()
            compose.waitUntil(5_000) { app.prefs.notifyWhenDue }
            shot("alerts-settings")
            compose.onAllNodesWithContentDescription("Back")[0].performClick()
            compose.onAllNodesWithContentDescription("Back")[0].performClick()
            compose.onNodeWithTag("tab.printer").performClick()

            // A print, then failure detection sees spaghetti: the high-priority notification.
            compose.runOnIdle { nm().cancelAll() }
            app.printer.startDemoSampleForTest()
            compose.waitUntil(90_000) { app.printer.status.value?.state == uniffi.p1s_ffi.JobState.PRINTING }
            compose.waitUntil(60_000) { app.printer.watchVerdict.value != null }
            app.printer.trigger(uniffi.p1s_ffi.DemoEvent.SPAGHETTI)
            compose.waitUntil(120_000) { app.printer.watchAlert.value != null }
            compose.waitUntil(10_000) { nm().activeNotifications.any { it.notification.channelId == PrintNotifier.FAILURES } }
            shot("failure-alert")
            repeat(4) {
                if (has("watch.ignore")) compose.onNodeWithTag("watch.ignore").performClick()
                compose.waitForIdle()
                runCatching { compose.waitUntil(8_000) { app.printer.watchAlert.value == null } }
            }

            // Leaving mid-print sets the reminder; coming back cancels it.
            compose.waitUntil(60_000) { (app.printer.status.value?.remainingMinutes ?: 0u) > 0u }
            scenario.moveToState(Lifecycle.State.CREATED)
            compose.waitUntil(10_000) { alarmSet() }
            scenario.moveToState(Lifecycle.State.RESUMED)
            compose.waitUntil(10_000) { !alarmSet() }

            // When the reminder goes off, it says the print should be done.
            compose.runOnIdle { nm().cancelAll() }
            app.sendBroadcast(Intent(app, PrintNotifier.DueReceiver::class.java).putExtra("job", "calibration-cube"))
            compose.waitUntil(10_000) { nm().activeNotifications.any { it.id == 1 && it.notification.channelId == PrintNotifier.CHANNEL } }
            val due = nm().activeNotifications.first { it.id == 1 }
            assertTrue(due.notification.extras.getString("android.title") == "Print due to finish")

            app.printer.perform("Stop") { it.stop() }
            compose.waitUntil(60_000) { app.printer.status.value?.jobActive == false }
            compose.runOnIdle { nm().cancelAll() }
        }
    }
}
