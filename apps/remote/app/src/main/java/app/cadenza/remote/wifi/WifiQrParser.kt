package app.cadenza.remote.wifi

internal data class WifiQrCode(
    val ssid: String,
    val passphrase: String,
    val securityType: String,
)

internal object WifiQrParser {
    fun parse(text: String): WifiQrCode? {
        if (!text.startsWith(PREFIX)) return null
        val fields = splitFields(text.removePrefix(PREFIX)).mapNotNull(::keyValue).toMap()
        val ssid = fields["S"]?.takeIf { it.isNotEmpty() } ?: return null
        val securityType =
            when (fields["T"]?.uppercase()) {
                "WPA", "WPA2" -> "WPA2"
                "WPA3", "SAE" -> "WPA3"
                "", "NOPASS" -> "OPEN"
                else -> return null
            }
        return WifiQrCode(ssid, fields["P"].orEmpty(), securityType)
    }

    private const val PREFIX = "WIFI:"

    private fun splitFields(body: String): List<String> {
        val fields = mutableListOf<String>()
        val current = StringBuilder()
        var escaped = false
        for (character in body) {
            when {
                escaped -> {
                    current.append(character)
                    escaped = false
                }
                character == '\\' -> escaped = true
                character == ';' -> {
                    fields += current.toString()
                    current.clear()
                }
                else -> current.append(character)
            }
        }
        fields += current.toString()
        return fields
    }

    private fun keyValue(field: String): Pair<String, String>? {
        val separator = field.indexOf(':')
        if (separator <= 0) return null
        return field.substring(0, separator) to field.substring(separator + 1)
    }
}
