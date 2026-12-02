package app.cadenza.remote

import android.graphics.Bitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.onRoot
import java.io.File

internal fun captureEvidence(
    compose: ComposeContentTestRule,
    name: String,
    node: SemanticsNodeInteraction = compose.onRoot(),
) {
    compose.waitForIdle()
    val directory = File(requireNotNull(System.getProperty("cadenza.evidence.directory"))).apply { mkdirs() }
    File(directory, "$name.png").outputStream().use {
        check(node.captureToImage().asAndroidBitmap().compress(Bitmap.CompressFormat.PNG, 100, it))
    }
}
