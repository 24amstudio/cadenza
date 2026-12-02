package app.cadenza.remote.clipboard

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import androidx.core.content.FileProvider
import java.io.File

internal interface ClipboardPort {
    fun readShareableText(): String?

    fun readShareableImage(): ByteArray?

    fun writeText(text: String)

    fun writeImage(
        bytes: ByteArray,
        mimeType: String,
    )

    fun startListening(onPrimaryClipChanged: () -> Unit)

    fun stopListening()
}

internal class AndroidClipboardPort(
    private val context: Context,
) : ClipboardPort {
    private val clipboard = context.getSystemService(ClipboardManager::class.java)
    private val resolver = context.contentResolver
    private var listener: ClipboardManager.OnPrimaryClipChangedListener? = null

    override fun readShareableText(): String? {
        val clip = clipboard.primaryClip ?: return null
        val description = clip.description
        if (isSensitive(description) || !description.hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN)) return null
        return clip
            .getItemAt(0)
            ?.text
            ?.toString()
            ?.takeIf(ClipboardSyncFrames::fits)
    }

    override fun readShareableImage(): ByteArray? {
        val clip = clipboard.primaryClip ?: return null
        if (isSensitive(clip.description) || clip.description.filterMimeTypes(IMAGE_ANY) == null) return null
        val uri = clip.getItemAt(0)?.uri ?: return null
        return ClipboardImages.encodeForWire(resolver, uri)
    }

    override fun writeText(text: String) {
        clipboard.setPrimaryClip(ClipData.newPlainText(CLIP_LABEL, text))
    }

    override fun writeImage(
        bytes: ByteArray,
        mimeType: String,
    ) {
        val directory = File(context.cacheDir, CLIPBOARD_DIRECTORY).apply { mkdirs() }
        val file = File(directory, "clip." + mimeType.substringAfter('/'))
        file.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(context, context.packageName + ".clipboard", file)
        clipboard.setPrimaryClip(ClipData.newUri(resolver, CLIP_LABEL, uri))
    }

    override fun startListening(onPrimaryClipChanged: () -> Unit) {
        stopListening()
        val changed = ClipboardManager.OnPrimaryClipChangedListener { onPrimaryClipChanged() }
        clipboard.addPrimaryClipChangedListener(changed)
        listener = changed
    }

    override fun stopListening() {
        listener?.let(clipboard::removePrimaryClipChangedListener)
        listener = null
    }

    private fun isSensitive(description: ClipDescription): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE) == true

    private companion object {
        const val CLIP_LABEL = "Cadenza"
        const val CLIPBOARD_DIRECTORY = "clipboard"
        const val IMAGE_ANY = "image/*"
    }
}
