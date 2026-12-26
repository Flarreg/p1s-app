package com.printdeck.android.ui.cover

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.StatusBadge
import com.printdeck.android.ui.alerts.levelColor
import com.printdeck.android.ui.stateTint
import uniffi.p1s_ffi.JobState

/**
 * The cover screen, with the phone folded: what a glance needs and the
 * three things worth doing from it. The rest is inside.
 */
@Composable
fun CoverScreen(app: PrintDeckApp) {
    val printer = app.printer
    val status by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val alerts by app.alerts.current.collectAsStateWithLifecycle()
    val pending by printer.pending.collectAsStateWithLifecycle()
    val confirmStop by app.prefs.confirmStop.collectAsStateWithLifecycle()
    var askStop by remember { mutableStateOf(false) }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(14.dp).testTag("cover"),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        val s = status
        if (s == null) {
            Column(Modifier.fillMaxWidth().padding(top = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(Format.connection(conn), style = MaterialTheme.typography.titleMedium)
                CircularProgressIndicator()
            }
            return@Column
        }
        alerts.firstOrNull()?.let { a ->
            Text(a.title, color = levelColor(a.level), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(s.jobName ?: "No job", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                StatusBadge(s.stateLabel, stateTint(s.state))
            }
            if (s.jobActive) Text(Format.percent(s.percent), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        }
        if (s.jobActive) {
            LinearProgressIndicator(
                progress = { ((s.percent?.toInt() ?: 0).coerceIn(0, 100)) / 100f },
                modifier = Modifier.fillMaxWidth().height(5.dp).clip(RoundedCornerShape(3.dp)),
                drawStopIndicator = {},
            )
            s.remainingMinutes?.let { Text("${Format.duration(it)} left", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Text(
            "Nozzle ${Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget, f)}  ·  Bed ${Format.tempWithTarget(s.bedTemp, s.bedTarget, f)}",
            style = MaterialTheme.typography.bodyMedium,
        )
        CoverCamera(app)
        if (s.jobActive) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (s.state == JobState.PAUSED) {
                    FilledTonalButton(onClick = { printer.perform("Resume", success = "Resumed") { it.resume() } }, enabled = pending == null, modifier = Modifier.weight(1f)) { Text("Resume") }
                } else {
                    FilledTonalButton(onClick = { printer.perform("Pause", success = "Paused") { it.pause() } }, enabled = pending == null, modifier = Modifier.weight(1f)) { Text("Pause") }
                }
                OutlinedButton(
                    onClick = { if (confirmStop) askStop = true else printer.perform("Stop", success = "Print stopped") { it.stop() } },
                    enabled = pending == null,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier.weight(1f),
                ) { Text("Stop") }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Light", modifier = Modifier.weight(1f))
            Switch(s.chamberLight == true, { on -> printer.perform(if (on) "Light on" else "Light off") { it.setLight(on) } })
        }
        Text(
            "Open the phone for everything else.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth(),
        )
    }
    if (askStop) {
        ConfirmDialog(
            title = "Stop this print?",
            message = "The job is canceled and can't be resumed.",
            confirm = "Stop print",
            onConfirm = { printer.perform("Stop", success = "Print stopped") { it.stop() } },
            onDismiss = { askStop = false },
        )
    }
}

@Composable
private fun CoverCamera(app: PrintDeckApp) {
    var on by rememberSaveable { mutableStateOf(false) }
    val frame by app.printer.cameraFrame.collectAsStateWithLifecycle()
    DisposableEffect(on) {
        if (on) app.printer.startCamera()
        onDispose { if (on) app.printer.stopCamera() }
    }
    val bitmap = remember(frame) { frame?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() } }
    if (on && bitmap != null) {
        Image(
            bitmap, contentDescription = "Camera view of the print bed", contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).clip(RoundedCornerShape(12.dp)).background(Color.Black),
        )
    }
    TextButton(onClick = { on = !on }) { Text(if (on) "Stop camera" else "Show camera") }
}
