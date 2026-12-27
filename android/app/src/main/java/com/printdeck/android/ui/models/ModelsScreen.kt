package com.printdeck.android.ui.models

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.ui.explore.ExploreScreen

/** The iPad's Library and Explore screens, as two parts of one tab. */
@Composable
fun ModelsScreen(app: PrintDeckApp) {
    var part by rememberSaveable { mutableIntStateOf(0) }
    val openReq by app.openPage.collectAsStateWithLifecycle()
    androidx.compose.runtime.LaunchedEffect(openReq) {
        when {
            openReq == "explore" -> { part = 1; app.openPage.value = null }
            openReq == "import" || openReq?.startsWith("model:") == true -> part = 0
        }
    }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
            listOf("Library", "Explore").forEachIndexed { i, t ->
                SegmentedButton(selected = part == i, onClick = { part = i }, shape = SegmentedButtonDefaults.itemShape(i, 2),
                    label = { Text(t) }, modifier = Modifier.testTag("models.tab.$i"))
            }
        }
        if (part == 0) LibraryScreen(
            app,
            onOpenFile = { app.incoming.open(it) },
            // Not sliced yet: through Explore's steps to the slice server, saved only.
            onImportUnsliced = { f -> app.explore.importAndPrint(f.bytes, f.name, null, print = false) },
        ) else ExploreScreen(app)
    }
}
