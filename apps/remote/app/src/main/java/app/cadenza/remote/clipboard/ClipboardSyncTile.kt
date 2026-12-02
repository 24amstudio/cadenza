package app.cadenza.remote.clipboard

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import app.cadenza.remote.MainActivity

class ClipboardSyncTile : TileService() {
    override fun onClick() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        val intent =
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(EXTRA_SYNC_CLIPBOARD, true)
        val pending =
            PendingIntent.getActivity(
                this,
                REQUEST_CODE,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        startActivityAndCollapse(pending)
    }

    companion object {
        const val EXTRA_SYNC_CLIPBOARD = "app.cadenza.remote.SYNC_CLIPBOARD"
        private const val REQUEST_CODE = 1
    }
}
