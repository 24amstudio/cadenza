package app.cadenza.remote.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WifiQrParserTest {
    @Test
    fun aWpaShareCodeYieldsTheNetworkAndPassphrase() {
        val code = WifiQrParser.parse("WIFI:T:WPA;S:Hotel_5G;P:correct horse;;")

        assertEquals(WifiQrCode("Hotel_5G", "correct horse", "WPA2"), code)
    }

    @Test
    fun escapedSeparatorsInThePassphraseStayInsideTheValue() {
        val code = WifiQrParser.parse("WIFI:T:WPA;S:Cafe;P:pa\\;ss\\\\word;;")

        assertEquals("pa;ss\\word", code?.passphrase)
    }

    @Test
    fun anOpenNetworkNeedsNoPassphraseAndAnotherPrefixIsRefused() {
        assertEquals("OPEN", WifiQrParser.parse("WIFI:T:nopass;S:Lobby;;")?.securityType)
        assertNull(WifiQrParser.parse("https://example.com"))
        assertNull(WifiQrParser.parse("WIFI:T:WEP;S:Old;P:abcde;;"))
    }
}
