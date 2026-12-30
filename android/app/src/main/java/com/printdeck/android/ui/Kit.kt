package com.printdeck.android.ui

import androidx.compose.material.icons.outlined.UnfoldMore
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButtonColors
import androidx.compose.material3.SegmentedButton as M3SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRowScope
import androidx.compose.material3.SliderColors
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SwitchColors
import androidx.compose.material3.SwitchDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.dp

/*
 * PrintDeck's own takes on the stock Material controls, so every screen gets the
 * same quieter look: neutral greys with the accent used only for what is on.
 * Screens import these under the Material names, so call sites stay as they were.
 */

/** A switch with a white thumb on the accent when on, and a plain grey track when off. */
@Composable
fun Switch(
    checked: Boolean,
    onCheckedChange: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
    thumbContent: (@Composable () -> Unit)? = null,
    enabled: Boolean = true,
    colors: SwitchColors = pdSwitchColors(),
    interactionSource: MutableInteractionSource? = null,
) = androidx.compose.material3.Switch(checked, onCheckedChange, modifier, thumbContent, enabled, colors, interactionSource)

@Composable
fun pdSwitchColors(): SwitchColors {
    val c = MaterialTheme.colorScheme
    return SwitchDefaults.colors(
        checkedThumbColor = Color.White,
        checkedTrackColor = c.primary,
        checkedBorderColor = Color.Transparent,
        checkedIconColor = c.primary,
        uncheckedThumbColor = Color(0xFFB9BEC3),
        uncheckedTrackColor = c.surfaceContainerHighest,
        uncheckedBorderColor = Color.Transparent,
        disabledCheckedThumbColor = Color.White.copy(alpha = 0.6f),
        disabledCheckedTrackColor = c.primary.copy(alpha = 0.35f),
        disabledCheckedBorderColor = Color.Transparent,
        disabledUncheckedThumbColor = Color(0xFFB9BEC3).copy(alpha = 0.4f),
        disabledUncheckedTrackColor = c.surfaceContainerHighest.copy(alpha = 0.5f),
        disabledUncheckedBorderColor = Color.Transparent,
    )
}

/** A thin slider: a 4 dp track and a small round thumb, with no step dots or end dot. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Slider(
    value: Float,
    onValueChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    valueRange: ClosedFloatingPointRange<Float> = 0f..1f,
    steps: Int = 0,
    onValueChangeFinished: (() -> Unit)? = null,
    colors: SliderColors = pdSliderColors(),
    interactionSource: MutableInteractionSource? = null,
) {
    val source = interactionSource ?: remember { MutableInteractionSource() }
    val thumbColor = if (enabled) Color.White else Color(0xFF6F767C)
    androidx.compose.material3.Slider(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier,
        enabled = enabled,
        onValueChangeFinished = onValueChangeFinished,
        colors = colors,
        interactionSource = source,
        steps = steps,
        thumb = {
            Box(Modifier.size(22.dp).shadow(2.dp, CircleShape).background(thumbColor, CircleShape))
        },
        track = { state ->
            SliderDefaults.Track(
                sliderState = state,
                modifier = Modifier.height(4.dp),
                enabled = enabled,
                colors = colors,
                drawStopIndicator = null,
                drawTick = { _, _ -> },
                thumbTrackGapSize = 0.dp,
                trackInsideCornerSize = 2.dp,
            )
        },
        valueRange = valueRange,
    )
}

@Composable
fun pdSliderColors(): SliderColors {
    val c = MaterialTheme.colorScheme
    return SliderDefaults.colors(
        activeTrackColor = c.primary,
        inactiveTrackColor = Color(0xFF464C52),
        disabledActiveTrackColor = c.onSurface.copy(alpha = 0.3f),
        disabledInactiveTrackColor = c.surfaceContainerHighest.copy(alpha = 0.6f),
        activeTickColor = Color.Transparent,
        inactiveTickColor = Color.Transparent,
    )
}

/** A segment with no check mark: the chosen one is a lighter grey, as on the iPad. */
@Composable
fun SingleChoiceSegmentedButtonRowScope.SegmentedButton(
    selected: Boolean,
    onClick: () -> Unit,
    shape: Shape,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    colors: SegmentedButtonColors = pdSegmentColors(),
    border: BorderStroke = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
    interactionSource: MutableInteractionSource? = null,
    icon: @Composable () -> Unit = {},
    label: @Composable () -> Unit,
) {
    M3SegmentedButton(
        selected = selected, onClick = onClick, shape = shape, modifier = modifier, enabled = enabled,
        colors = colors, border = border, interactionSource = interactionSource, icon = icon, label = label,
    )
}

@Composable
fun pdSegmentColors(): SegmentedButtonColors {
    val c = MaterialTheme.colorScheme
    return SegmentedButtonDefaults.colors(
        activeContainerColor = Color(0xFF41474D),
        activeContentColor = c.onSurface,
        activeBorderColor = c.outlineVariant,
        inactiveContainerColor = c.surfaceContainer,
        inactiveContentColor = c.onSurfaceVariant,
        inactiveBorderColor = c.outlineVariant,
    )
}

/** Messages at the foot of the screen: a raised dark panel, not the pale Material one. */
@Composable
fun SnackbarHost(hostState: SnackbarHostState, modifier: Modifier = Modifier) {
    val c = MaterialTheme.colorScheme
    androidx.compose.material3.SnackbarHost(hostState, modifier) { data ->
        androidx.compose.material3.Snackbar(
            data,
            shape = RoundedCornerShape(14.dp),
            containerColor = Color(0xFF30353A),
            contentColor = c.onSurface,
            actionColor = c.primary,
            dismissActionContentColor = c.onSurfaceVariant,
        )
    }
}

/** A quiet secondary button: light text on a thin grey outline, so the accent stays for the main action. */
@Composable
fun OutlinedButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    shape: Shape = androidx.compose.material3.ButtonDefaults.outlinedShape,
    colors: androidx.compose.material3.ButtonColors = androidx.compose.material3.ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.onSurface),
    elevation: androidx.compose.material3.ButtonElevation? = null,
    border: BorderStroke? = BorderStroke(1.dp, if (enabled) Color(0xFF4A5056) else MaterialTheme.colorScheme.outlineVariant),
    contentPadding: androidx.compose.foundation.layout.PaddingValues = androidx.compose.material3.ButtonDefaults.ContentPadding,
    interactionSource: MutableInteractionSource? = null,
    content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit,
) = androidx.compose.material3.OutlinedButton(onClick, modifier, enabled, shape, colors, elevation, border, contentPadding, interactionSource, content)

/** A determinate bar: one even rounded track, with no gap or end dot. */
@Composable
fun LinearProgressIndicator(
    progress: () -> Float,
    modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.primary,
    trackColor: Color = Color(0xFF3A4046),
    strokeCap: androidx.compose.ui.graphics.StrokeCap = androidx.compose.ui.graphics.StrokeCap.Round,
    gapSize: androidx.compose.ui.unit.Dp = 0.dp,
    drawStopIndicator: androidx.compose.ui.graphics.drawscope.DrawScope.() -> Unit = {},
) = androidx.compose.material3.LinearProgressIndicator(progress, modifier, color, trackColor, strokeCap, gapSize, drawStopIndicator)

/** The same bar for work of unknown length. */
@Composable
fun LinearProgressIndicator(
    modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.primary,
    trackColor: Color = Color(0xFF3A4046),
    strokeCap: androidx.compose.ui.graphics.StrokeCap = androidx.compose.ui.graphics.StrokeCap.Round,
) = androidx.compose.material3.LinearProgressIndicator(modifier, color, trackColor, strokeCap, 0.dp)

/** The value of a choice at the end of a settings row: grey text with up-and-down arrows, as Android and the iPad show a menu. */
@Composable
fun ChoiceButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    androidx.compose.material3.TextButton(
        onClick = onClick, enabled = enabled, modifier = modifier,
        colors = androidx.compose.material3.ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(start = 12.dp, end = 4.dp),
    ) {
        androidx.compose.material3.Text(text, style = MaterialTheme.typography.bodyLarge)
        androidx.compose.material3.Icon(androidx.compose.material.icons.Icons.Outlined.UnfoldMore, null, Modifier.size(18.dp))
    }
}
