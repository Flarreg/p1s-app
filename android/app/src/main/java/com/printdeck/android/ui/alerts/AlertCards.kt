package com.printdeck.android.ui.alerts

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.AlertCenter
import com.printdeck.android.ui.theme.LocalStatusColors
import uniffi.p1s_ffi.AlertLevel
import uniffi.p1s_ffi.AlertOrigin
import uniffi.p1s_ffi.AlertPlace
import uniffi.p1s_ffi.IssueAlert

@Composable
fun levelColor(level: AlertLevel): Color {
    val c = LocalStatusColors.current
    return when (level) {
        AlertLevel.CRITICAL -> c.red
        AlertLevel.SERIOUS -> c.orange
        AlertLevel.MINOR -> c.yellow
    }
}

/** What needs attention, most urgent first. A critical one opens with its steps showing. */
@Composable
fun AlertCards(app: PrintDeckApp, onOpenControls: () -> Unit, here: AlertPlace? = null) {
    val alerts by app.alerts.current.collectAsStateWithLifecycle()
    if (alerts.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        val emergency by app.printer.emergencyRunning.collectAsStateWithLifecycle()
        alerts.forEach { a ->
            AlertCard(app, a, here, onOpenControls, stop = if (a.level == AlertLevel.CRITICAL && (a.origin == AlertOrigin.PRINTER || a.origin == AlertOrigin.DEMO)) {
                { HoldToStop(disabled = emergency) { app.printer.emergencyStop() } }
            } else null)
        }
    }
}

/**
 * A job that failed with a printer error code: the printer's own words for it
 * in plain language, with the code after them for looking up or support. As on
 * the iPad's Needs attention panel, it opens the Device page.
 */
@Composable
fun PrinterErrorCard(app: PrintDeckApp, s: uniffi.p1s_ffi.StatusSnapshot) {
    val code = s.errorCode ?: return
    val shown = code.replace('_', '-')
    val detail = s.errorText?.let { "$it Printer code $shown." }
        ?: "The printer reports error $shown. Check the printer's screen for what it says."
    val tint = levelColor(AlertLevel.CRITICAL)
    Surface(shape = RoundedCornerShape(16.dp), color = tint.copy(alpha = 0.12f), modifier = Modifier.fillMaxWidth().testTag("alert.printerError")) {
        Column(Modifier.clickable { app.open(AlertPlace.DEVICE) }.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.ErrorOutline, contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(10.dp))
                Text("The printer stopped with an error", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            }
            Text(detail, style = MaterialTheme.typography.bodyMedium)
            Text("How to fix", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun AlertCard(app: PrintDeckApp, a: IssueAlert, here: AlertPlace?, onOpenControls: () -> Unit, stop: (@Composable () -> Unit)?) {
    var open by rememberSaveable(a.id) { mutableStateOf(a.level == AlertLevel.CRITICAL) }
    val tint = levelColor(a.level)
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = tint.copy(alpha = 0.12f),
        modifier = Modifier.fillMaxWidth().then(if (com.printdeck.android.ui.theme.LocalLook.current.reducedMotion) Modifier else Modifier.animateContentSize()).testTag("alert.${a.id}"),
    ) {
        Column(Modifier.clickable { open = !open }.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    when (a.level) {
                        AlertLevel.CRITICAL -> Icons.Outlined.ErrorOutline
                        AlertLevel.SERIOUS -> Icons.Outlined.WarningAmber
                        AlertLevel.MINOR -> Icons.Outlined.Info
                    },
                    contentDescription = AlertCenter.name(a.level),
                    tint = tint,
                    modifier = Modifier.size(22.dp),
                )
                Spacer(Modifier.width(10.dp))
                Text(a.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Icon(if (open) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, contentDescription = if (open) "Hide the steps" else "Show how to fix it")
            }
            Text(a.why, style = MaterialTheme.typography.bodyMedium)
            if (a.level == AlertLevel.CRITICAL) {
                Text(AlertCenter.GATE_RULE, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (open) {
                if (a.risk.isNotBlank()) Labeled("If you print anyway", a.risk)
                // Emergency stop and the control that fixes it sit above the steps, so it's in reach without scrolling.
                if (stop != null) WarningControls(app)
                stop?.invoke()
                // No button to the page this card is already on.
                val place = a.goTo
                if (place != null && place != here) {
                    FilledTonalButton(onClick = { if (place == AlertPlace.CONTROLS) onOpenControls() else app.open(place) }) {
                        Text(when (place) {
                            AlertPlace.CONTROLS -> "Open Controls"
                            AlertPlace.DEVICE -> "Open Device"
                            AlertPlace.MAINTENANCE -> "Open Maintenance"
                            AlertPlace.SD_CARD -> "Open SD card"
                            AlertPlace.SETTINGS -> "Open Settings"
                        })
                    }
                }
                if (a.steps.isNotEmpty()) {
                    Text("How to fix it", style = MaterialTheme.typography.labelLarge)
                    a.steps.forEachIndexed { i, step ->
                        Row {
                            Text("${i + 1}.", fontWeight = FontWeight.SemiBold, modifier = Modifier.widthIn(min = 22.dp))
                            Text(step, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                } else if (a.fix.isNotBlank()) {
                    Labeled("How to fix it", a.fix)
                }
                if (a.fixedWhen.isNotBlank()) Labeled("You'll know it's fixed when", a.fixedWhen)
                if (a.codeNote.isNotBlank()) Text(a.codeNote, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(when (a.origin) {
                    AlertOrigin.PRINTER -> "Reported by the printer"
                    AlertOrigin.MAINTENANCE_LOG -> "From your maintenance log. Clears when you mark it done."
                    AlertOrigin.DEMO -> "Test alert from the demo printer"
                    AlertOrigin.SPOOL_TRACKER -> "This app's count of the roll. Clears when you load a new one or fix the count."
                }, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (a.origin == AlertOrigin.MAINTENANCE_LOG && a.id.startsWith("maint:")) {
                    androidx.compose.material3.TextButton(onClick = { app.maintenance.markDone(a.id.removePrefix("maint:")) }) { Text("I've done it") }
                }
                if (a.origin == AlertOrigin.SPOOL_TRACKER) a.id.removePrefix("spool:").toUIntOrNull()?.let { tray ->
                    androidx.compose.material3.TextButton(onClick = { app.spools.refill(tray) }) { Text("I loaded a new roll") }
                }
            }
        }
    }
}

@Composable
private fun Labeled(label: String, text: String) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, style = MaterialTheme.typography.labelLarge)
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}
