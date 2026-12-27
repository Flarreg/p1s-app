package com.printdeck.android.ui.common

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.printdeck.android.model.SmartSearchState

/** A search field with the filters this screen understands shown as chips under it. */
@Composable
fun SmartSearchField(
    state: SmartSearchState,
    onChange: (SmartSearchState) -> Unit,
    prompt: String,
    values: Map<String, List<String>>,
    modifier: Modifier = Modifier,
) {
    Column(modifier.fillMaxWidth()) {
        OutlinedTextField(
            value = state.text,
            onValueChange = { onChange(state.copy(text = it)) },
            placeholder = { Text(prompt) },
            leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
            trailingIcon = if (!state.isEmpty) ({
                IconButton(onClick = { onChange(SmartSearchState()) }) { Icon(Icons.Outlined.Close, contentDescription = "Clear search") }
            }) else null,
            singleLine = true,
            shape = MaterialTheme.shapes.extraLarge,
            modifier = Modifier.fillMaxWidth().testTag("search.field"),
        )
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            state.chips.forEach { chip ->
                InputChip(
                    selected = true,
                    onClick = { onChange(state.copy(chips = state.chips - chip)) },
                    label = { Text(chip.second) },
                    trailingIcon = { Icon(Icons.Outlined.Close, contentDescription = "Remove ${chip.second}") },
                )
            }
            values.forEach { (key, list) ->
                list.filter { v -> state.chips.none { it.first == key && it.second.equals(v, true) } }.forEach { v ->
                    FilterChip(
                        selected = false,
                        onClick = { onChange(state.copy(chips = state.chips.filter { it.first != key } + (key to v))) },
                        label = { Text(v.replaceFirstChar { it.uppercase() }) },
                    )
                }
            }
        }
    }
}
