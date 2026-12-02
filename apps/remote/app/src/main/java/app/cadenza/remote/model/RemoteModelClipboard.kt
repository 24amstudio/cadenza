package app.cadenza.remote.model

import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

internal const val CLIPBOARD_SYNC_ENABLED = "clipboard_sync_enabled"

fun RemoteModel.setClipboardSyncEnabled(enabled: Boolean) {
    mutable.update { it.copy(clipboardSyncEnabled = enabled) }
    viewModelScope.launch(ioDispatcher) { preferences.write(CLIPBOARD_SYNC_ENABLED to enabled.toString()) }
}
