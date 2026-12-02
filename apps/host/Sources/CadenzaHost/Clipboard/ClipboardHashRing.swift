struct ClipboardHashRing {
    static let capacity = 10

    private var digests: [String] = []

    func contains(_ digest: String) -> Bool {
        digests.contains(digest)
    }

    @discardableResult
    mutating func insert(_ digest: String) -> Bool {
        guard !digests.contains(digest) else { return false }
        if digests.count == Self.capacity { digests.removeFirst() }
        digests.append(digest)
        return true
    }
}
