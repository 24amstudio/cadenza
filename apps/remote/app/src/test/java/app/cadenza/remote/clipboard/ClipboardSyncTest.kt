package app.cadenza.remote.clipboard

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClipboardSyncTest {
    private val remoteId = "00000000-0000-4000-8000-000000000001"
    private val hostId = "00000000-0000-4000-8000-000000000002"

    @Test
    fun digestMatchesTheStandardSha256Vector() {
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            ClipboardSyncFrames.digest("abc"),
        )
    }

    @Test
    fun aFrameDecodesOnlyWhenItsPayloadMatchesItsDigest() {
        val item = ClipboardItem("clip-1", remoteId, ClipboardSyncFrames.digest("Hello"), "Hello", 7L)
        val frame = ClipboardSyncFrames.encode(item)
        assertEquals(item, ClipboardSyncFrames.decode(frame))

        frame.put("payload", "Changed")
        assertNull(ClipboardSyncFrames.decode(frame))
    }

    @Test
    fun aFrameIsRefusedWhenItIsNotPlainUtf8TextOrIsLargerThanTheCap() {
        val large = "x".repeat(ClipboardSyncFrames.MAX_TEXT_BYTES + 1)
        val oversized = ClipboardItem("clip-2", remoteId, ClipboardSyncFrames.digest(large), large, 1L)
        assertNull(ClipboardSyncFrames.decode(ClipboardSyncFrames.encode(oversized)))

        val image = ClipboardItem("clip-3", remoteId, ClipboardSyncFrames.digest("Hi"), "Hi", 1L)
        val imageFrame = ClipboardSyncFrames.encode(image)
        imageFrame.put("mime_type", "image/webp")
        assertNull(ClipboardSyncFrames.decode(imageFrame))
    }

    @Test
    fun anImageFrameDecodesOnlyWhenItsBytesCarryTheSignatureOfItsMimeType() {
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) + ByteArray(8)
        val payload =
            java.util.Base64
                .getEncoder()
                .encodeToString(png)
        val item = ClipboardItem("clip-4", hostId, ClipboardSyncFrames.digest(payload), payload, 3L, ClipboardSyncFrames.IMAGE_PNG)
        assertEquals(item, ClipboardSyncFrames.decode(ClipboardSyncFrames.encode(item)))

        val textAsPng =
            java.util.Base64
                .getEncoder()
                .encodeToString("not an image".toByteArray())
        val mislabelled =
            ClipboardItem("clip-5", hostId, ClipboardSyncFrames.digest(textAsPng), textAsPng, 3L, ClipboardSyncFrames.IMAGE_PNG)
        assertNull(ClipboardSyncFrames.decode(ClipboardSyncFrames.encode(mislabelled)))
    }

    @Test
    fun aCopiedImageIsSentAsWebpAndAnIncomingPngIsPlacedOnTheClipboard() {
        val webp = "RIFF".toByteArray() + ByteArray(4) + "WEBP".toByteArray() + ByteArray(4)
        val port = FakePort(null, image = webp)
        val sent = mutableListOf<JSONObject>()
        val sync = newSync(port, sent = sent)

        sync.setForeground(true)
        assertEquals(ClipboardSyncFrames.IMAGE_WEBP, sent.single().getString("mime_type"))

        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) + ByteArray(4)
        val payload =
            java.util.Base64
                .getEncoder()
                .encodeToString(png)
        sync.receive(
            ClipboardSyncFrames.encode(
                ClipboardItem("clip-6", hostId, ClipboardSyncFrames.digest(payload), payload, 4L, ClipboardSyncFrames.IMAGE_PNG),
            ),
        )
        assertEquals(listOf(ClipboardSyncFrames.IMAGE_PNG to png.toList()), port.imageWrites.map { it.first to it.second.toList() })
    }

    @Test
    fun anOversizedImageIsNotSent() {
        val port = FakePort(null, image = ByteArray(ClipboardSyncFrames.MAX_IMAGE_BYTES + 1))
        val sent = mutableListOf<JSONObject>()

        newSync(port, sent = sent).setForeground(true)

        assertTrue(sent.isEmpty())
    }

    @Test
    fun theLoopGuardRemembersTenDigestsAndForgetsTheOldest() {
        val ring = ClipboardDigestRing()
        assertTrue((0 until 11).map { ring.add("digest-$it") }.all { it })
        assertFalse(ring.add("digest-10"))
        assertTrue(ring.add("digest-0"))
    }

    @Test
    fun aCopyIsSentOnceAndTheEchoOfAReceivedClipIsNotSentBack() {
        val port = FakePort("Copied on the phone")
        val sent = mutableListOf<JSONObject>()
        val notices = mutableListOf<Unit>()
        val sync = newSync(port, sent = sent, notices = notices)

        sync.setForeground(true)
        assertEquals(listOf("Copied on the phone"), sent.map { it.getString("payload") })

        sync.receive(encodedFrom("From Mac"))
        assertEquals(listOf("From Mac"), port.writes)
        assertEquals(1, notices.size)
        assertEquals(1, sent.size)
    }

    @Test
    fun aClipReceivedInTheBackgroundWaitsForTheAppToOpen() {
        val port = FakePort(null)
        val notices = mutableListOf<Unit>()
        val sync = newSync(port, notices = notices)

        sync.receive(encodedFrom("Background copy"))
        assertTrue(port.writes.isEmpty())
        assertTrue(notices.isEmpty())

        sync.setForeground(true)
        assertEquals(listOf("Background copy"), port.writes)
        assertEquals(1, notices.size)
    }

    @Test
    fun aDisabledSyncNeitherSendsNorAppliesClipsAndDoesNotSendCopiesMadeWhileOff() {
        var enabled = false
        val port = FakePort("Copied while off")
        val sent = mutableListOf<JSONObject>()
        val notices = mutableListOf<Unit>()
        val sync = newSync(port, sent = sent, notices = notices, enabled = { enabled })

        sync.setForeground(true)
        sync.receive(encodedFrom("From Mac"))
        assertTrue(sent.isEmpty())
        assertTrue(port.writes.isEmpty())
        assertTrue(notices.isEmpty())

        enabled = true
        sync.sendPrimaryClip()
        assertTrue(sent.isEmpty())
    }

    @Test
    fun aCopyMadeWhileDisconnectedIsSentOnceTheSessionCanShareIt() {
        var connected = false
        val port = FakePort("Offline copy")
        val sent = mutableListOf<JSONObject>()
        val sync = newSync(port, sent = sent, canShare = { connected })

        sync.setForeground(true)
        assertTrue(sent.isEmpty())

        connected = true
        sync.onConnected()
        assertEquals(listOf("Offline copy"), sent.map { it.getString("payload") })
        sync.onConnected()
        assertEquals(1, sent.size)
    }

    @Test
    fun reconnectDoesNotReadOrSendTheClipboardWhileInBackground() {
        val sent = mutableListOf<JSONObject>()
        val port = FakePort("Private copy")
        val sync = newSync(port, sent = sent)

        sync.onConnected()

        assertTrue(sent.isEmpty())
        assertEquals(0, port.reads)
    }

    private fun encodedFrom(text: String): JSONObject =
        ClipboardSyncFrames.encode(ClipboardItem("clip-$text", hostId, ClipboardSyncFrames.digest(text), text, 2L))

    private fun newSync(
        port: FakePort,
        sent: MutableList<JSONObject> = mutableListOf(),
        notices: MutableList<Unit> = mutableListOf(),
        canShare: () -> Boolean = { true },
        enabled: () -> Boolean = { true },
    ) = ClipboardSync(
        port = port,
        now = { 1_000L },
        newId = { "00000000-0000-4000-8000-00000000000a" },
        localDeviceId = { remoteId },
        enabled = enabled,
        canShare = canShare,
        send = { sent += it },
        onCopiedFromMac = { notices += Unit },
    )

    private class FakePort(
        private var current: String?,
        private val image: ByteArray? = null,
    ) : ClipboardPort {
        val writes = mutableListOf<String>()
        val imageWrites = mutableListOf<Pair<String, ByteArray>>()
        var reads = 0
        private var listener: (() -> Unit)? = null

        override fun readShareableText(): String? {
            reads++
            return current
        }

        override fun readShareableImage(): ByteArray? = image

        override fun writeImage(
            bytes: ByteArray,
            mimeType: String,
        ) {
            imageWrites += mimeType to bytes
        }

        override fun writeText(text: String) {
            current = text
            writes += text
            listener?.invoke()
        }

        override fun startListening(onPrimaryClipChanged: () -> Unit) {
            listener = onPrimaryClipChanged
        }

        override fun stopListening() {
            listener = null
        }
    }
}
