package com.printdeck.android.ui.print

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.p1s_ffi.AlertOrigin
import uniffi.p1s_ffi.IssueAlert

private const val WAIT_SECONDS = 3
private const val PHRASE = "print anyway"
private val CriticalRed = Color(0xFF8E1B14)

/** Shows the warning gate when a print start is waiting on it. Placed once, at the root. */
@Composable
fun GateHost(app: PrintDeckApp) {
    val gate by app.alerts.gate.collectAsStateWithLifecycle()
    val g = gate ?: return
    if (g.critical) CriticalGate(g.alerts) { app.alerts.answer(it) }
    else SeriousGate(g.alerts) { app.alerts.answer(it) }
}

/** Serious problems: one "Print anyway?". */
@Composable
private fun SeriousGate(alerts: List<IssueAlert>, answer: (Boolean) -> Unit) {
    AlertDialog(
        onDismissRequest = { answer(false) },
        icon = { Icon(Icons.Outlined.WarningAmber, contentDescription = null) },
        title = { Text("Print anyway?") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("There's something you should sort out first. You can still print.")
                alerts.forEach { a ->
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(a.title, fontWeight = FontWeight.SemiBold)
                        Text(a.risk.ifBlank { a.why }, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { answer(true) }, modifier = Modifier.testTag("gate.anyway")) { Text("Print anyway") } },
        dismissButton = { TextButton(onClick = { answer(false) }) { Text("Don't print") } },
    )
}

/**
 * Critical problems: three different steps. The second and third wait a few
 * seconds before they can be passed, and the last takes typing and a hold.
 */
@Composable
private fun CriticalGate(alerts: List<IssueAlert>, answer: (Boolean) -> Unit) {
    var step by remember { mutableIntStateOf(1) }
    var secondsLeft by remember { mutableIntStateOf(0) }
    val haptics = androidx.compose.ui.platform.LocalHapticFeedback.current
    val hapticsOn = com.printdeck.android.ui.theme.LocalLook.current.haptics
    LaunchedEffect(step) {
        if (step == 1) { secondsLeft = 0; return@LaunchedEffect }
        // As on the iPad: a warning buzz at each step past the first.
        if (hapticsOn) haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
        secondsLeft = WAIT_SECONDS
        while (secondsLeft > 0) { delay(1000); secondsLeft -= 1 }
    }
    Dialog(
        onDismissRequest = { answer(false) },
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        Column(
            Modifier
                .fillMaxSize()
                .background(if (step == 1) MaterialTheme.colorScheme.surface else CriticalRed)
                .statusBarsPadding()
                .navigationBarsPadding()
                .imePadding()
                .testTag("gate.critical"),
        ) {
            val onRed = step > 1
            val text = if (onRed) Color.White else MaterialTheme.colorScheme.onSurface
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(24.dp).widthIn(max = 640.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                when (step) {
                    1 -> {
                        Header("Step 1 of 3: critical problem", if (alerts.size == 1) alerts[0].title else "${alerts.size} critical problems", text)
                        Text("Until this is fixed, printing takes three confirmations. Here's what's wrong and how to fix it.", color = text)
                        alerts.forEach { a ->
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(a.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, color = text)
                                Text(origin(a.origin), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text(a.why, color = text)
                                a.steps.forEachIndexed { i, s ->
                                    Row { Text("${i + 1}.", modifier = Modifier.widthIn(min = 22.dp), color = text); Text(s, color = text) }
                                }
                            }
                        }
                    }
                    2 -> {
                        Header("Step 2 of 3: what can happen", "Printing now can break your printer", text)
                        Text("Here's what it can cost you if this goes wrong.", color = text)
                        alerts.forEach { a -> if (a.risk.isNotBlank()) Consequence(a.risk) }
                        Text("What a repair means", fontWeight = FontWeight.SemiBold, color = text)
                        Consequence("The damaged part has to be repaired or replaced before you can print again.")
                        Consequence("Parts can take days to arrive, and the printer can't be used until then.")
                        Consequence("The print itself is likely to fail and waste the filament.")
                    }
                    else -> FinalStep(alerts, secondsLeft, answer)
                }
            }
            if (step < 3) {
                Column(Modifier.padding(horizontal = 24.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { answer(false) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                        colors = if (onRed) ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = CriticalRed) else ButtonDefaults.buttonColors(),
                    ) { Text("Don't print", fontWeight = FontWeight.SemiBold) }
                    OutlinedButton(
                        onClick = { step += 1 },
                        enabled = secondsLeft == 0,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("gate.next"),
                    ) {
                        Text(
                            when {
                                step == 1 -> "Print anyway…"
                                secondsLeft > 0 -> "I understand the risk ($secondsLeft)"
                                else -> "I understand the risk"
                            },
                            color = if (onRed) Color.White else MaterialTheme.colorScheme.primary,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun FinalStep(alerts: List<IssueAlert>, secondsLeft: Int, answer: (Boolean) -> Unit) {
    var typed by remember { mutableStateOf("") }
    val typedOk = typed.trim().lowercase() == PHRASE
    Header("Step 3 of 3", "Final chance", Color.White)
    Text("You're about to print past a critical warning. If it goes wrong, the damage to the printer is done and can't be undone.", color = Color.White, style = MaterialTheme.typography.titleMedium)
    alerts.forEach { Text("• ${it.title}", color = Color.White, fontWeight = FontWeight.SemiBold) }
    Text("To print anyway, type \"$PHRASE\" below.", color = Color.White)
    OutlinedTextField(
        typed, { typed = it },
        placeholder = { Text("Type the two words here", color = Color.White.copy(alpha = 0.5f)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
        colors = OutlinedTextFieldDefaults.colors(
            focusedTextColor = Color.White, unfocusedTextColor = Color.White,
            focusedBorderColor = Color.White, unfocusedBorderColor = Color.White.copy(alpha = 0.5f), cursorColor = Color.White,
        ),
        modifier = Modifier.fillMaxWidth().testTag("gate.type"),
    )
    HoldToPrint(
        label = when {
            secondsLeft > 0 -> "Wait $secondsLeft s"
            !typedOk -> "Type $PHRASE first"
            alerts.size == 1 -> "Hold to print with the ${alerts[0].title.lowercase()}"
            else -> "Hold to print with ${alerts.size} critical problems"
        },
        enabled = typedOk && secondsLeft == 0,
    ) { answer(true) }
    Button(
        onClick = { answer(false) },
        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
        colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = CriticalRed),
    ) { Text("Don't print", fontWeight = FontWeight.SemiBold) }
}

/** Press and hold for two seconds, with the bar filling. */
@Composable
private fun HoldToPrint(label: String, enabled: Boolean, onDone: () -> Unit) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(Color.Black.copy(alpha = if (enabled) 0.35f else 0.18f))
            .testTag("gate.hold")
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                detectTapGestures(onPress = {
                    val run = scope.launch {
                        progress.snapTo(0f)
                        progress.animateTo(1f, tween(2000, easing = LinearEasing))
                        onDone()
                    }
                    tryAwaitRelease()
                    if (progress.value < 1f) run.cancel()
                    scope.launch { progress.animateTo(0f, tween(200)) }
                })
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.align(Alignment.CenterStart).fillMaxHeight().fillMaxWidth(progress.value).background(Color.White.copy(alpha = 0.25f)))
        Text(label, color = Color.White.copy(alpha = if (enabled) 1f else 0.6f), fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp))
    }
}

@Composable
private fun Header(kicker: String, title: String, color: Color) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.ErrorOutline, contentDescription = null, tint = color, modifier = Modifier.size(36.dp))
        Spacer(Modifier.width(12.dp))
        Column {
            Text(kicker, color = color.copy(alpha = 0.8f), style = MaterialTheme.typography.labelLarge)
            Text(title, color = color, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        }
    }
}

@Composable
private fun Consequence(text: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(Icons.Outlined.Cancel, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp).padding(top = 2.dp))
        Spacer(Modifier.width(10.dp))
        Text(text, color = Color.White)
    }
}

private fun origin(o: AlertOrigin) = when (o) {
    AlertOrigin.PRINTER -> "Reported by the printer"
    AlertOrigin.MAINTENANCE_LOG -> "From your maintenance log"
    AlertOrigin.DEMO -> "Test alert from the demo printer"
    AlertOrigin.SPOOL_TRACKER -> "From this app's count of the roll"
}
