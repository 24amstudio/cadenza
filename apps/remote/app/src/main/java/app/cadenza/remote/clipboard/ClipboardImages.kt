package app.cadenza.remote.clipboard

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.core.graphics.scale
import java.io.ByteArrayOutputStream
import kotlin.math.max

internal object ClipboardImages {
    const val MAX_EDGE_PIXELS = 2048
    private const val WEBP_QUALITY = 85

    fun encodeForWire(
        resolver: ContentResolver,
        uri: Uri,
    ): ByteArray? {
        val bitmap = decodeBounded(resolver, uri) ?: return null
        val fitted = fit(bitmap)
        val output = ByteArrayOutputStream()
        if (!fitted.compress(Bitmap.CompressFormat.WEBP_LOSSY, WEBP_QUALITY, output)) return null
        return output.toByteArray().takeIf { it.size <= ClipboardSyncFrames.MAX_IMAGE_BYTES }
    }

    private fun decodeBounded(
        resolver: ContentResolver,
        uri: Uri,
    ): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val options =
            BitmapFactory.Options().apply {
                inSampleSize = sampleSize(max(bounds.outWidth, bounds.outHeight))
            }
        return resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
    }

    private fun sampleSize(longestEdge: Int): Int {
        var size = 1
        while (longestEdge / (size * 2) >= MAX_EDGE_PIXELS) size *= 2
        return size
    }

    private fun fit(bitmap: Bitmap): Bitmap {
        val longest = max(bitmap.width, bitmap.height)
        if (longest <= MAX_EDGE_PIXELS) return bitmap
        val scale = MAX_EDGE_PIXELS.toFloat() / longest
        return bitmap.scale(
            (bitmap.width * scale).toInt().coerceAtLeast(1),
            (bitmap.height * scale).toInt().coerceAtLeast(1),
            true,
        )
    }
}
