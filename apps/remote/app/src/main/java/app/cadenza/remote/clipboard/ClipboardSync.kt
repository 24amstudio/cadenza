package app.cadenza.remote.clipboard

import org.json.JSONObject
import java.util.Base64

internal class ClipboardSync(
    private val port: ClipboardPort,
    private val now: () -> Long,
    private val newId: () -> String,
    private val localDeviceId: () -> String?,
    private val enabled: () -> Boolean,
    private val canShare: () -> Boolean,
    private val send: (JSONObject) -> Unit,
    private val onCopiedFromMac: () -> Unit,
    private val onLatest: (String) -> Unit = {},
) {
    private val digests = ClipboardDigestRing()
    private var foreground = false
    private var pending: ClipboardItem? = null
    private var latest: ClipboardItem? = null

    fun setForeground(visible: Boolean) {
        foreground = visible
        if (!visible) {
            port.stopListening()
            return
        }
        pending?.let { item ->
            pending = null
            apply(item)
        }
        port.startListening(::sendPrimaryClip)
        sendPrimaryClip()
    }

    fun sendPrimaryClip() {
        if (!canShare()) return
        val deviceId = localDeviceId() ?: return
        val (mimeType, payload) = readShareable() ?: return
        val digest = ClipboardSyncFrames.digest(payload)
        if (!digests.add(digest) || !enabled()) return
        val item = ClipboardItem(newId(), deviceId, digest, payload, now(), mimeType)
        remember(item)
        send(ClipboardSyncFrames.encode(item))
    }

    fun onConnected() {
        if (foreground) sendPrimaryClip()
    }

    fun copyLatest() {
        latest?.let(::apply)
    }

    fun receive(clipboard: JSONObject?) {
        if (!enabled()) return
        val item = ClipboardSyncFrames.decode(clipboard) ?: return
        if (!digests.add(item.sha256)) return
        if (foreground) apply(item) else pending = item
    }

    private fun readShareable(): Pair<String, String>? {
        port.readShareableText()?.let { return ClipboardSyncFrames.TEXT_PLAIN to it }
        val webp = port.readShareableImage() ?: return null
        if (webp.size > ClipboardSyncFrames.MAX_IMAGE_BYTES) return null
        return ClipboardSyncFrames.IMAGE_WEBP to Base64.getEncoder().encodeToString(webp)
    }

    private fun apply(item: ClipboardItem) {
        if (item.mimeType == ClipboardSyncFrames.TEXT_PLAIN) {
            port.writeText(item.payload)
        } else {
            port.writeImage(Base64.getDecoder().decode(item.payload), item.mimeType)
        }
        remember(item)
        onCopiedFromMac()
    }

    private fun remember(item: ClipboardItem) {
        latest = item
        onLatest(preview(item))
    }

    private fun preview(item: ClipboardItem): String =
        if (item.mimeType == ClipboardSyncFrames.TEXT_PLAIN) item.payload.take(PREVIEW_CHARS) else "Image"

    private companion object {
        const val PREVIEW_CHARS = 120
    }
}
