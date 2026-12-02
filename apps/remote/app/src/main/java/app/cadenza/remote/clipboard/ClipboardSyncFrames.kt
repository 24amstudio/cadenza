package app.cadenza.remote.clipboard

import org.json.JSONObject
import java.security.MessageDigest
import java.util.Base64

internal data class ClipboardItem(
    val clipId: String,
    val originDeviceId: String,
    val sha256: String,
    val payload: String,
    val timestampMs: Long,
    val mimeType: String = ClipboardSyncFrames.TEXT_PLAIN,
)

internal object ClipboardSyncFrames {
    const val TEXT_PLAIN = "text/plain"
    const val IMAGE_WEBP = "image/webp"
    const val IMAGE_PNG = "image/png"
    const val MAX_TEXT_BYTES = 262_144
    const val MAX_IMAGE_BYTES = 783_360

    fun digest(payload: String): String {
        val algorithm = MessageDigest.getInstance("SHA-256")
        val hash = algorithm.digest(payload.toByteArray(Charsets.UTF_8))
        return hash.joinToString("") { "%02x".format(it) }
    }

    fun fits(text: String): Boolean {
        val size = text.toByteArray(Charsets.UTF_8).size
        return text.isNotEmpty() && size <= MAX_TEXT_BYTES
    }

    fun encode(item: ClipboardItem): JSONObject =
        JSONObject()
            .put("clip_id", item.clipId)
            .put("origin_device_id", item.originDeviceId)
            .put("sha256", item.sha256)
            .put("mime_type", item.mimeType)
            .put("encoding", encodingFor(item.mimeType))
            .put("payload", item.payload)
            .put("timestamp_ms", item.timestampMs)

    fun decode(clipboard: JSONObject?): ClipboardItem? {
        clipboard ?: return null
        val item =
            ClipboardItem(
                clipId = clipboard.optString("clip_id"),
                originDeviceId = clipboard.optString("origin_device_id"),
                sha256 = clipboard.optString("sha256"),
                payload = clipboard.optString("payload"),
                timestampMs = clipboard.optLong("timestamp_ms"),
                mimeType = clipboard.optString("mime_type"),
            )
        val valid =
            item.clipId.isNotBlank() &&
                item.originDeviceId.isNotBlank() &&
                item.sha256 == digest(item.payload) &&
                clipboard.optString("encoding") == encodingFor(item.mimeType) &&
                contentFits(item)
        return item.takeIf { valid }
    }

    fun encodingFor(mimeType: String): String =
        when (mimeType) {
            IMAGE_WEBP -> "webp_base64"
            IMAGE_PNG -> "png_base64"
            else -> "utf8"
        }

    private fun contentFits(item: ClipboardItem): Boolean =
        when (item.mimeType) {
            TEXT_PLAIN -> fits(item.payload)
            IMAGE_WEBP, IMAGE_PNG -> imageFits(item.payload, item.mimeType)
            else -> false
        }

    private fun imageFits(
        payload: String,
        mimeType: String,
    ): Boolean {
        val bytes = runCatching { Base64.getDecoder().decode(payload) }.getOrNull() ?: return false
        return bytes.size <= MAX_IMAGE_BYTES && hasSignature(bytes, mimeType)
    }

    private fun hasSignature(
        bytes: ByteArray,
        mimeType: String,
    ): Boolean =
        when (mimeType) {
            IMAGE_PNG -> bytes.size >= PNG_SIGNATURE.size && PNG_SIGNATURE.indices.all { bytes[it] == PNG_SIGNATURE[it] }
            IMAGE_WEBP ->
                bytes.size >= 12 && bytes.copyOfRange(0, 4).contentEquals(RIFF) &&
                    bytes.copyOfRange(8, 12).contentEquals(WEBP)
            else -> false
        }

    private val PNG_SIGNATURE = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
    private val RIFF = "RIFF".toByteArray(Charsets.US_ASCII)
    private val WEBP = "WEBP".toByteArray(Charsets.US_ASCII)
}
