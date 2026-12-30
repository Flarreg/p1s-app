package com.printdeck.android.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import com.printdeck.android.model.Appearance

// PrintDeck's green, from the app icon, on plain dark greys. No gradients,
// no glow: a tool, not a toy.
private val Green = Color(0xFF00B043)
private val GreenDark = Color(0xFF008C37)

private val Dark = darkColorScheme(
    primary = Color(0xFF3DDC74),
    onPrimary = Color(0xFF00391A),
    primaryContainer = Color(0xFF00522A),
    onPrimaryContainer = Color(0xFF9CF7B3),
    // Tonal buttons, the bottom bar's pill and chips are plain grey: the accent is
    // kept for what is on or the one main action, as on the iPad.
    secondary = Color(0xFFB9BEC3),
    onSecondary = Color(0xFF1B1F22),
    secondaryContainer = Color(0xFF33383D),
    onSecondaryContainer = Color(0xFFE3E5E7),
    tertiary = Color(0xFF8FC2FF),
    onTertiary = Color(0xFF0B2540),
    tertiaryContainer = Color(0xFF33383D),
    onTertiaryContainer = Color(0xFFE3E5E7),
    surfaceTint = Color(0xFF2A2E32),
    inverseSurface = Color(0xFF30353A),
    inverseOnSurface = Color(0xFFE3E5E7),
    inversePrimary = Color(0xFF3DDC74),
    background = Color(0xFF101214),
    onBackground = Color(0xFFE3E5E7),
    surface = Color(0xFF101214),
    onSurface = Color(0xFFE3E5E7),
    surfaceVariant = Color(0xFF2A2E32),
    onSurfaceVariant = Color(0xFFB9BEC3),
    surfaceContainerLowest = Color(0xFF0B0D0E),
    surfaceContainerLow = Color(0xFF16191C),
    surfaceContainer = Color(0xFF1B1F22),
    surfaceContainerHigh = Color(0xFF22262A),
    surfaceContainerHighest = Color(0xFF2B3034),
    outline = Color(0xFF6F767C),
    outlineVariant = Color(0xFF3A3F44),
    error = Color(0xFFFF8A80),
    onError = Color(0xFF5F1410),
    errorContainer = Color(0xFF7A1F19),
    onErrorContainer = Color(0xFFFFDAD5),
)

private val Light = lightColorScheme(
    primary = GreenDark,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFB7F2C7),
    onPrimaryContainer = Color(0xFF00210D),
    background = Color(0xFFF7F8F9),
    surface = Color(0xFFF7F8F9),
    surfaceContainerLow = Color(0xFFF0F2F3),
    surfaceContainer = Color(0xFFEAECEE),
    surfaceContainerHigh = Color(0xFFE4E6E8),
    surfaceContainerHighest = Color(0xFFDEE1E3),
)

/** Colours that mean something: they stay the same whatever the theme. */
@Immutable
data class StatusColors(val green: Color, val yellow: Color, val orange: Color, val red: Color, val blue: Color, val gold: Color)

private val DarkStatus = StatusColors(Color(0xFF3DDC74), Color(0xFFF2C94C), Color(0xFFFF9F43), Color(0xFFFF6B5E), Color(0xFF5AA9FF), Color(0xFFFFD60A))
private val LightStatus = StatusColors(Color(0xFF138A3E), Color(0xFF9A6B00), Color(0xFFB85400), Color(0xFFC4281C), Color(0xFF1565C0), Color(0xFF9A6700))

val LocalStatusColors = staticCompositionLocalOf { DarkStatus }

/** The look chosen in Settings › Appearance. */
data class Look(
    val accent: Color? = null,
    val trueBlack: Boolean = false,
    /** Color-blind friendly: blue, orange and purple instead of yellow, orange and red on alert badges. */
    val safeAlerts: Boolean = false,
    val textScale: Float = 1f,
    val tinted: Boolean = false,
    val tint: Float = 1f,
    /** Settings › Appearance › Density: tighter rows and gaps. */
    val compact: Boolean = false,
    /** Settings › Appearance › Motion: Reduced, or the system's Remove animations. */
    val reducedMotion: Boolean = false,
    /** Settings › Appearance › Haptics. */
    val haptics: Boolean = true,
    /** Settings › Appearance › Font: Rounded. Android has no system rounded face, so Nunito (SIL OFL) is bundled. */
    val rounded: Boolean = false,
    /** Settings › Appearance › Surfaces: Glass lets the background tint show in the panels, Solid keeps them plain. */
    val glass: Boolean = true,
)

@OptIn(androidx.compose.ui.text.ExperimentalTextApi::class)
private val Rounded = androidx.compose.ui.text.font.FontFamily(
    listOf(400, 500, 600, 700).map { w ->
        androidx.compose.ui.text.font.Font(com.printdeck.android.R.font.nunito, androidx.compose.ui.text.font.FontWeight(w),
            variationSettings = androidx.compose.ui.text.font.FontVariation.Settings(androidx.compose.ui.text.font.FontVariation.weight(w)))
    }
)

private fun Typography.withFamily(f: androidx.compose.ui.text.font.FontFamily) = Typography(
    displayLarge = displayLarge.copy(fontFamily = f), displayMedium = displayMedium.copy(fontFamily = f), displaySmall = displaySmall.copy(fontFamily = f),
    headlineLarge = headlineLarge.copy(fontFamily = f), headlineMedium = headlineMedium.copy(fontFamily = f), headlineSmall = headlineSmall.copy(fontFamily = f),
    titleLarge = titleLarge.copy(fontFamily = f), titleMedium = titleMedium.copy(fontFamily = f), titleSmall = titleSmall.copy(fontFamily = f),
    bodyLarge = bodyLarge.copy(fontFamily = f), bodyMedium = bodyMedium.copy(fontFamily = f), bodySmall = bodySmall.copy(fontFamily = f),
    labelLarge = labelLarge.copy(fontFamily = f), labelMedium = labelMedium.copy(fontFamily = f), labelSmall = labelSmall.copy(fontFamily = f),
)

/** The look in force, for rows, gaps, animations and haptics. */
val LocalLook = staticCompositionLocalOf { Look() }

@Composable
fun PrintDeckTheme(appearance: Appearance, look: Look = Look(), content: @Composable () -> Unit) {
    val dark = when (appearance) {
        Appearance.DARK -> true
        Appearance.LIGHT -> false
        Appearance.SYSTEM -> isSystemInDarkTheme()
    }
    var scheme = if (dark) Dark else Light
    look.accent?.let { a -> scheme = scheme.copy(primary = if (dark) a else a.darken(), onPrimary = if (dark) Color(0xFF0B0D0E) else Color.White) }
    if (dark && look.trueBlack) scheme = scheme.copy(background = Color.Black, surface = Color.Black)
    if (look.tinted) {
        val wash = (look.accent ?: scheme.primary).copy(alpha = (0.06f * look.tint).coerceIn(0f, 0.2f))
        scheme = scheme.copy(background = wash.compositeOver(scheme.background), surface = wash.compositeOver(scheme.surface))
        if (look.glass) scheme = scheme.copy(
            surfaceContainerLow = wash.compositeOver(scheme.surfaceContainerLow),
            surfaceContainer = wash.compositeOver(scheme.surfaceContainer),
            surfaceContainerHigh = wash.compositeOver(scheme.surfaceContainerHigh),
            surfaceContainerHighest = wash.compositeOver(scheme.surfaceContainerHighest),
        )
    }
    var status = if (dark) DarkStatus else LightStatus
    if (look.safeAlerts) status = status.copy(yellow = status.blue, red = if (dark) Color(0xFFB18CFF) else Color(0xFF6A3FB5))
    val density = androidx.compose.ui.platform.LocalDensity.current
    androidx.compose.runtime.CompositionLocalProvider(
        LocalStatusColors provides status,
        LocalLook provides look,
        androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(density.density, density.fontScale * look.textScale),
    ) {
        MaterialTheme(colorScheme = scheme, typography = if (look.rounded) Typography().withFamily(Rounded) else Typography(), content = content)
    }
}

private fun Color.darken() = Color(red * 0.62f, green * 0.62f, blue * 0.62f, alpha)


val Brand = Green
