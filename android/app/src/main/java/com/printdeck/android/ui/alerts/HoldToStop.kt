package com.printdeck.android.ui.alerts

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

private val StopFill = Color(0xFFD70015)

/**
 * Emergency stop as a press-and-hold: a second's hold, with the bar filling,
 * so it can't go off by a brush of the hand but needs no popup.
 */
@Composable
fun HoldToStop(disabled: Boolean, onStop: () -> Unit) {
    val progress = remember { Animatable(0f) }
    var holding by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val hapticsOn = com.printdeck.android.ui.theme.LocalLook.current.haptics
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(StopFill)
            .alpha(if (disabled) 0.5f else 1f)
            .semantics {
                role = Role.Button
                contentDescription = "Emergency stop. Turns both heaters off, runs every fan at full and turns the light on. A running print is stopped for good. Press and hold for one second."
                onClick { if (!disabled) onStop(); true }
            }
            .pointerInput(disabled, hapticsOn) {
                if (disabled) return@pointerInput
                detectTapGestures(onPress = {
                    holding = true
                    if (hapticsOn) haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    val run = scope.launch {
                        progress.snapTo(0f)
                        progress.animateTo(1f, tween(1000, easing = LinearEasing))
                        onStop()
                    }
                    tryAwaitRelease()
                    holding = false
                    if (progress.value < 1f) run.cancel()
                    scope.launch { progress.animateTo(0f, tween(200)) }
                })
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        // matchParentSize, not fillMaxHeight: in a column with room to spare,
        // fillMaxHeight made the button fill the whole screen.
        Box(Modifier.matchParentSize()) { Box(Modifier.fillMaxHeight().fillMaxWidth(progress.value).background(Color.Black.copy(alpha = 0.3f))) }
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = androidx.compose.foundation.layout.Arrangement.Center) {
            Icon(Icons.Outlined.StopCircle, contentDescription = null, tint = Color.White)
            Spacer(Modifier.width(8.dp))
            Text(if (holding) "Keep holding…" else "Hold for emergency stop", color = Color.White, fontWeight = FontWeight.SemiBold)
        }
    }
}
