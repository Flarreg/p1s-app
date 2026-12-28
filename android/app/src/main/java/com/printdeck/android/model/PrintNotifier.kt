package com.printdeck.android.model

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.printdeck.android.R
import com.printdeck.android.MainActivity
import uniffi.p1s_ffi.JobState
import uniffi.p1s_ffi.StatusSnapshot

/**
 * "Your print is due to finish" reminders, as on the iPad (PrintNotifier.swift).
 * When the app goes to the background mid-print, one reminder is set for the
 * finish time the printer last reported; coming back cancels it, since the
 * live status takes over. Android way: an inexact alarm, which needs no
 * special permission, and a notification channel of its own.
 */
object PrintNotifier {
    const val CHANNEL = "print-due"
    private const val REQUEST = 41

    const val FAILURES = "print-failures"

    fun createChannel(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Print due to finish", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "A reminder when a print should be done, if PrintDeck was closed."
            }
        )
        nm.createNotificationChannel(
            NotificationChannel(FAILURES, "Print may be failing", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When failure detection sees spaghetti, a loose part or heater trouble."
            }
        )
    }

    /** Failure detection raised an alert, as the iPad's FailureNotifier. */
    fun postFailure(context: Context, finding: uniffi.p1s_ffi.WatchFinding, job: String?) {
        val name = job?.takeIf { it.isNotEmpty() } ?: "Your print"
        post(context, finding.title, "$name: ${finding.detail}", 2, FAILURES)
    }

    fun isAllowed(context: Context): Boolean =
        (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
            NotificationManagerCompat.from(context).areNotificationsEnabled()

    fun scheduleIfPrinting(context: Context, status: StatusSnapshot?, enabled: Boolean) {
        cancel(context)
        if (!enabled || status == null || !status.jobActive || status.state == JobState.PAUSED) return
        val minutes = status.remainingMinutes?.toLong() ?: return
        if (minutes <= 0) return
        val job = status.jobName?.takeIf { it.isNotEmpty() } ?: "Your print"
        val am = context.getSystemService(AlarmManager::class.java) ?: return
        val at = System.currentTimeMillis() + minutes * 60_000
        am.set(AlarmManager.RTC_WAKEUP, at, pending(context, job))
        scheduledFor = at
    }

    /** When the reminder set now goes off; null when none is set. */
    @Volatile var scheduledFor: Long? = null
        private set

    fun cancel(context: Context) {
        context.getSystemService(AlarmManager::class.java)?.cancel(pending(context, null))
        scheduledFor = null
    }

    private fun pending(context: Context, job: String?): PendingIntent {
        val i = Intent(context, DueReceiver::class.java).apply { job?.let { putExtra("job", it) } }
        return PendingIntent.getBroadcast(context, REQUEST, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun post(context: Context, title: String, body: String, id: Int, channel: String = CHANNEL) {
        if (!isAllowed(context)) return
        val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        runCatching { NotificationManagerCompat.from(context).notify(id, n) }
    }

    class DueReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val job = intent.getStringExtra("job") ?: "Your print"
            post(context, "Print due to finish", "$job should be done now, going by the time left when you closed the app.", 1)
        }
    }
}
