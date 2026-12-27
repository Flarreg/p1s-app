package com.printdeck.android.ui.cad

import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.printdeck.android.model.cad.CadFormat
import com.printdeck.android.model.cad.ValueParser
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToLong

/** Parameter names and per-field expressions, for typed values like "width / 2". */
interface CadExpressions {
    val variables: Map<String, Double>
    fun expression(key: String): String?
    fun setExpression(key: String, text: String?)
}

object NoExpressions : CadExpressions {
    override val variables = emptyMap<String, Double>()
    override fun expression(key: String): String? = null
    override fun setExpression(key: String, text: String?) {}
}

val LocalCadExpressions = compositionLocalOf<CadExpressions> { NoExpressions }

/**
 * A number with a name, as the iPad's NumberField: type a value, a sum or a
 * parameter name, or drag sideways on the name to change it as the model
 * updates (0.1 mm or 0.5° per step).
 */
@Composable
fun NumberField(
    title: String,
    value: Double,
    onChange: (Double) -> Unit,
    unit: String = "mm",
    allowNegative: Boolean = false,
    zeroText: String? = null,
    key: String? = null,
    modifier: Modifier = Modifier,
) {
    val expressions = LocalCadExpressions.current
    val fullKey = key?.let { if (unit == "°") "°$it" else it }
    val expression = fullKey?.let { expressions.expression(it) }
    fun shown() = expression ?: if (value == 0.0 && zeroText != null) "" else CadFormat.number(value, 3)
    var text by remember { mutableStateOf(shown()) }
    var focused by remember { mutableStateOf(false) }
    var scrubStart by remember { mutableStateOf<Double?>(null) }
    val focus = LocalFocusManager.current
    val density = LocalDensity.current.density
    LaunchedEffect(value, expression) { if (!focused) text = shown() }

    fun commit() {
        val t = text.trim()
        if (t.isEmpty() && zeroText != null) {
            if (fullKey != null && expression != null) expressions.setExpression(fullKey, null)
            onChange(0.0); return
        }
        var v = ValueParser.parse(t, expressions.variables) ?: run { text = shown(); return }
        if (!allowNegative) v = abs(v)
        if (fullKey != null) {
            if (ValueParser.usesNames(t)) { if (expression != t) expressions.setExpression(fullKey, t) }
            else if (expression != null) expressions.setExpression(fullKey, null)
        }
        if (v != value) onChange(v) else text = shown()
    }

    Column(modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            var current by remember { mutableStateOf(value) }
            current = value
            Text(
                title,
                style = MaterialTheme.typography.bodyLarge,
                color = if (scrubStart != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.pointerInput(unit, allowNegative) {
                    var dx = 0f
                    detectHorizontalDragGestures(
                        onDragStart = {
                            if (focused) { focus.clearFocus(); commit() }
                            scrubStart = current; dx = 0f
                            if (fullKey != null && expression != null) expressions.setExpression(fullKey, null)
                        },
                        onDragEnd = { scrubStart = null },
                        onDragCancel = { scrubStart = null },
                    ) { change, amount ->
                        change.consume()
                        dx += amount / density
                        val step = if (unit == "°") 0.5 else 0.1
                        var v = (scrubStart ?: current) + dx * step
                        v = (v / step).roundToLong() * step
                        if (!allowNegative) v = max(0.0, v)
                        if (v != current) onChange(v)
                    }
                },
            )
            Spacer(Modifier.weight(1f))
            Column(horizontalAlignment = Alignment.End) {
                BasicTextField(
                    value = text,
                    onValueChange = { text = it },
                    singleLine = true,
                    textStyle = TextStyle(color = MaterialTheme.colorScheme.onSurface, textAlign = TextAlign.End, fontSize = MaterialTheme.typography.bodyLarge.fontSize),
                    cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Done, autoCorrectEnabled = false),
                    keyboardActions = KeyboardActions(onDone = { commit(); focus.clearFocus() }),
                    decorationBox = { inner ->
                        if (text.isEmpty()) Text(zeroText ?: "0", color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.End, modifier = Modifier.widthIn(min = 40.dp))
                        inner()
                    },
                    modifier = Modifier
                        .widthIn(min = 56.dp, max = if (expression == null) 120.dp else 170.dp)
                        .testTag("field.$title")
                        .semantics { contentDescription = title }
                        .onFocusChanged { s -> if (focused && !s.isFocused) commit(); focused = s.isFocused },
                )
                if (expression != null && !focused) Text("= ${CadFormat.number(value)}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(unit, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp).width(24.dp))
        }
    }
}

/** A thin line between rows of a panel. */
@Composable
fun RowDivider() = HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)

