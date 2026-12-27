package com.printdeck.android.ui.explore

import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.ExploreModel
import com.printdeck.android.model.Format
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A model from Explore, downloaded and sliced: its picture, what the print takes, anything to check, and Print. */
@Composable
fun ReadyToPrintScreen(app: PrintDeckApp, review: ExploreModel.Review) {
    val ready = review.ready
    val m = ready.model
    var plate by remember { mutableStateOf(m.plates.firstOrNull()?.index ?: 1u) }
    var sending by remember { mutableStateOf(false) }
    BackHandler(enabled = !sending) { app.explore.keepForLater(review) }
    val thumb by produceState<ImageBitmap?>(null, m.id) {
        value = withContext(Dispatchers.IO) { app.library.thumbnail(m)?.let { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() } }
    }
    val info = m.plates.firstOrNull { it.index == plate }
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().testTag("ready.screen")) {
        Row(Modifier.fillMaxWidth().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { app.explore.keepForLater(review) }, enabled = !sending) { Text("Not now") }
            Text("Ready to print", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f).padding(start = 8.dp))
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Box(Modifier.fillMaxWidth().height(300.dp).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(16.dp)), contentAlignment = Alignment.Center) {
                thumb?.let { Image(it, "Picture of ${m.name}", Modifier.fillMaxSize().padding(16.dp)) }
                    ?: Icon(Icons.Outlined.ViewInAr, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.size(48.dp))
            }
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(m.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, maxLines = 3)
                m.sourceSite?.let { Text("From $it", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            if (m.plates.size > 1) {
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    m.plates.forEachIndexed { i, p ->
                        SegmentedButton(selected = plate == p.index, onClick = { plate = p.index }, shape = SegmentedButtonDefaults.itemShape(i, m.plates.size), label = { Text("Plate ${p.index}") })
                    }
                }
            }
            Section(null) {
                Fact("Print time", Format.duration(info?.printMinutes))
                info?.weightGrams?.let { Fact("Filament", "%.0f g".format(it)) }
                Fact("Sliced", if (ready.slicedByServer) "On your slice server" else "Already sliced in the file")
                ready.convertedFrom?.let { Fact("Converted", "From $it to STL") }
            }
            if (ready.notes.isNotEmpty()) Text(ready.notes.joinToString(" "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (ready.warnings.isNotEmpty()) Section(null) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    ready.warnings.forEach { w ->
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Icon(Icons.Outlined.WarningAmber, null, tint = LocalStatusColors.current.orange, modifier = Modifier.size(18.dp))
                            Text(w, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
            }
        }
        Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = {
                sending = true
                if (app.explore.pendingReview.value?.id == review.id) app.explore.pendingReview.value = null
                app.printer.show("Sending ${m.name} to the printer…", false)
                app.explore.sendLater(m, plate)
            }, enabled = !sending, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).testTag("ready.print")) {
                Text(if (ready.warnings.isEmpty()) "Print" else "Print anyway", fontWeight = FontWeight.SemiBold)
            }
            Text("${m.name} is saved in your library either way.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Fact(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(label, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        Text(value)
    }
}
