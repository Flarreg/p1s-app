package com.printdeck.android.ui

import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.testTag
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import uniffi.p1s_ffi.JobState
import com.printdeck.android.ui.theme.LocalStatusColors

/** A titled group of rows on a raised surface, like a settings group. */
@Composable
fun Section(
    title: String?,
    modifier: Modifier = Modifier,
    trailing: (@Composable () -> Unit)? = null,
    footer: String? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(modifier.fillMaxWidth()) {
        if (title != null || trailing != null) {
            Row(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    title ?: "",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                trailing?.invoke()
            }
        }
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(content = content)
        }
        if (footer != null) {
            Text(
                footer,
                style = MaterialTheme.typography.bodySmall.copy(fontSize = androidx.compose.ui.unit.TextUnit(13f, androidx.compose.ui.unit.TextUnitType.Sp), lineHeight = androidx.compose.ui.unit.TextUnit(18f, androidx.compose.ui.unit.TextUnitType.Sp)),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp),
            )
        }
    }
}

/** One line in a [Section]: icon, title, then the value at the end. */
@Composable
fun ReadingRow(
    title: String,
    value: String,
    icon: ImageVector? = null,
    detail: String? = null,
    divider: Boolean = true,
    onClick: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    Column {
        Row(
            Modifier
                .fillMaxWidth()
                .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
                .heightIn(min = if (com.printdeck.android.ui.theme.LocalLook.current.compact) 44.dp else 52.dp)
                .padding(horizontal = 16.dp, vertical = if (com.printdeck.android.ui.theme.LocalLook.current.compact) 6.dp else 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) {
                Icon(icon, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(14.dp))
            }
            Text(title, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (detail != null) {
                Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.width(10.dp))
            }
            if (trailing != null) trailing() else Text(value, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
        }
        if (divider) HorizontalDivider(Modifier.padding(start = if (icon != null) 52.dp else 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
    }
}

@Composable
fun StatusBadge(text: String, tint: Color) {
    Surface(color = tint.copy(alpha = 0.16f), shape = RoundedCornerShape(50)) {
        Text(
            text,
            color = tint,
            style = MaterialTheme.typography.labelLarge,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
        )
    }
}

@Composable
fun stateTint(state: JobState): Color {
    val c = LocalStatusColors.current
    return when (state) {
        JobState.PRINTING, JobState.PREPARING -> c.blue
        JobState.PAUSED -> c.yellow
        JobState.FINISHED -> c.green
        JobState.FAILED -> c.red
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
}

/** A question before something that can't be taken back. */
@Composable
fun ConfirmDialog(
    title: String,
    message: String,
    confirm: String,
    destructive: Boolean = true,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = {
            TextButton(onClick = { onDismiss(); onConfirm() }) {
                Text(confirm, color = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

val ScreenPadding = Arrangement.spacedBy(20.dp)

/** Where a control's last command stands, in a few words under it, as on the iPad. */
@Composable
fun CommandStatus(app: com.printdeck.android.PrintDeckApp, key: String, idle: String? = null, modifier: Modifier = Modifier) {
    val states by app.printer.commandStates.collectAsStateWithLifecycle()
    val st = states[key]
    val colors = LocalStatusColors.current
    val time = java.text.DateFormat.getTimeInstance(java.text.DateFormat.MEDIUM)
    val (text, tint) = when (st) {
        com.printdeck.android.model.PrinterModel.CommandState.Sending -> "Sending…" to MaterialTheme.colorScheme.onSurfaceVariant
        is com.printdeck.android.model.PrinterModel.CommandState.Confirmed -> "Printer confirmed at ${time.format(java.util.Date(st.at))}" to MaterialTheme.colorScheme.onSurfaceVariant
        is com.printdeck.android.model.PrinterModel.CommandState.Unverified -> "Sent, not confirmed by the printer yet" to colors.orange
        is com.printdeck.android.model.PrinterModel.CommandState.Refused -> "Refused: ${st.reason}" to colors.red
        null -> (idle ?: return) to MaterialTheme.colorScheme.onSurfaceVariant
    }
    Text(text, style = MaterialTheme.typography.bodySmall, color = tint, modifier = modifier.padding(horizontal = 16.dp, vertical = 4.dp).testTag("status.$key"))
}

/** Whether a keyed command is on its way, so its button can wait. */
@Composable
fun sending(app: com.printdeck.android.PrintDeckApp, key: String): Boolean {
    val states by app.printer.commandStates.collectAsStateWithLifecycle()
    return states[key] == com.printdeck.android.model.PrinterModel.CommandState.Sending
}

/** A row in a [Section] that does something: an accent icon and label, and a chevron, as in a settings list. */
@Composable
fun ActionRow(
    title: String,
    icon: ImageVector?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val tint = if (enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(14.dp))
        }
        Text(title, style = MaterialTheme.typography.bodyLarge, color = tint, modifier = Modifier.weight(1f))
        Icon(androidx.compose.material.icons.Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
