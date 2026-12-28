package com.printdeck.android.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import com.printdeck.android.ui.theme.LocalLook

/** How many buzzes went out, for tests: the emulator has no motor to feel. */
object Buzz {
    @Volatile var count = 0
}

/** A buzz that honours Settings › Appearance › Haptics, as the iPad's dsHaptic does. */
@Composable
fun rememberBuzz(): (HapticFeedbackType) -> Unit {
    val haptics = LocalHapticFeedback.current
    val on = LocalLook.current.haptics
    return remember(haptics, on) { { type -> if (on) { Buzz.count += 1; haptics.performHapticFeedback(type) } } }
}

/** Buzzes when [trigger] changes, with the kind [pick] chooses for that change (none for null). */
@Composable
fun <T> BuzzOn(trigger: T, pick: (old: T, new: T) -> HapticFeedbackType?) {
    val buzz = rememberBuzz()
    var previous by remember { mutableStateOf(trigger) }
    LaunchedEffect(trigger) {
        if (previous != trigger) {
            pick(previous, trigger)?.let(buzz)
            previous = trigger
        }
    }
}
