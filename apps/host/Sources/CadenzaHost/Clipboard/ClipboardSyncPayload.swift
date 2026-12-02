import CryptoKit
import Foundation

struct ClipboardSyncPayload: Codable, Sendable, Equatable {
    static let maximumTextBytes = 262_144
    private static let maximumImageFrameOverheadBytes = 4_096
    static let maximumImageBytes = ((Wire.maximumMessageBytes - maximumImageFrameOverheadBytes) / 4) * 3

    var clipId: String
    var originDeviceId: String
    var sha256: String
    var mimeType: String
    var encoding: String
    var payload: String
    var timestampMs: Int64

    init(text: String, clipId: String, originDeviceId: String, timestampMs: Int64) {
        self.clipId = clipId
        self.originDeviceId = originDeviceId
        self.sha256 = Self.digest(of: text)
        self.mimeType = "text/plain"
        self.encoding = "utf8"
        self.payload = text
        self.timestampMs = timestampMs
    }

    init(png: Data, clipId: String, originDeviceId: String, timestampMs: Int64) {
        self.clipId = clipId
        self.originDeviceId = originDeviceId
        self.payload = png.base64EncodedString()
        self.sha256 = Self.digest(of: payload)
        self.mimeType = "image/png"
        self.encoding = "png_base64"
        self.timestampMs = timestampMs
    }

    static func digest(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func validated() throws -> ClipboardSyncPayload {
        guard Wire.isIdentifier(clipId), Wire.isIdentifier(originDeviceId),
            !payload.isEmpty, sha256 == Self.digest(of: payload), hasValidContent
        else {
            throw CadenzaError.failure("invalid_command", "The clipboard item is invalid or too large.")
        }
        return self
    }

    private var hasValidContent: Bool {
        switch (mimeType, encoding) {
        case ("text/plain", "utf8"):
            return payload.utf8.count <= Self.maximumTextBytes
        case ("image/webp", "webp_base64"), ("image/png", "png_base64"):
            guard let data = Data(base64Encoded: payload), data.count <= Self.maximumImageBytes else { return false }
            return ClipboardImageCodec.isWebp(data) || ClipboardImageCodec.isPng(data)
        default:
            return false
        }
    }
}
