package app.cadenza.remote.clipboard

internal class ClipboardDigestRing(
    private val capacity: Int = 10,
) {
    private val digests = ArrayDeque<String>(capacity)

    fun add(digest: String): Boolean {
        if (digest in digests) return false
        if (digests.size == capacity) digests.removeFirst()
        digests.addLast(digest)
        return true
    }
}
