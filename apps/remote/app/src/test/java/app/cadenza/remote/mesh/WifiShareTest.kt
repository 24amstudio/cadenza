package app.cadenza.remote.mesh

import app.cadenza.remote.pairing.PairingKeyExchange
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Base64

class WifiShareTest {
    private val discoveryKey = ByteArray(16) { 7 }

    @Test
    fun shareKeyMatchesTheIndependentHkdfVectorUsedByTheHost() {
        val hex = WifiShare.shareKey(discoveryKey).joinToString("") { "%02x".format(it) }
        assertEquals("a9a55fceef2c37326df9c1aec279c6c89649c7d47565162b17b9292149e96d17", hex)
    }

    @Test
    fun aSealedPassphraseOpensOnlyWithTheSharedKey() {
        val key = WifiShare.shareKey(discoveryKey)
        val sealed = WifiShare.sealPassphrase("correct horse", key)

        val opened = PairingKeyExchange.openToken(Base64.getDecoder().decode(sealed), key)

        assertEquals("correct horse", String(opened, Charsets.UTF_8))
    }
}
