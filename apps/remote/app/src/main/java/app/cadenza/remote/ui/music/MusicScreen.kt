package app.cadenza.remote.ui.music

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.cadenza.remote.model.RemoteModel
import app.cadenza.remote.model.RemoteState
import app.cadenza.remote.ui.AnalyticsScreen
import app.cadenza.remote.ui.HomeScreen
import app.cadenza.remote.ui.SearchScreen

private enum class MusicSection(
    val label: String,
) {
    NowPlaying("Now Playing"),
    Search("Search"),
    Library("Library"),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MusicScreen(
    model: RemoteModel,
    state: RemoteState,
    wide: Boolean,
    restoreLyricsFocus: Boolean,
    onLyricsFocusRestored: () -> Unit,
    onOpenLyrics: () -> Unit,
) {
    var section by rememberSaveable { mutableStateOf(MusicSection.NowPlaying) }
    Column(Modifier.fillMaxSize()) {
        SingleChoiceSegmentedButtonRow(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            MusicSection.entries.forEachIndexed { index, item ->
                SegmentedButton(
                    selected = section == item,
                    onClick = { section = item },
                    shape = SegmentedButtonDefaults.itemShape(index, MusicSection.entries.size),
                ) { Text(item.label) }
            }
        }
        when (section) {
            MusicSection.NowPlaying ->
                HomeScreen(
                    model,
                    state,
                    wide,
                    restoreLyricsFocus,
                    onLyricsFocusRestored = onLyricsFocusRestored,
                    onOpenLyrics = onOpenLyrics,
                )
            MusicSection.Search -> SearchScreen(model, state)
            MusicSection.Library -> AnalyticsScreen(model, state)
        }
    }
}
