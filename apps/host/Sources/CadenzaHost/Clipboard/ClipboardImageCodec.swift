import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImageCodec {
    static let maximumEdgePixels = 2048
    static let maximumSourceImageBytes = 32 * 1_048_576
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    static func pngForWire(_ imageData: Data) -> Data? {
        guard let image = decode(imageData) else { return nil }
        var edge = maximumEdgePixels
        while true {
            guard let fitted = fit(image, longestEdge: edge),
                let encoded = encode(fitted, type: UTType.png.identifier)
            else { return nil }
            if encoded.count <= ClipboardSyncPayload.maximumImageBytes { return encoded }
            guard edge > 1 else { return nil }
            edge = max(1, edge * 3 / 4)
        }
    }

    static func isWebp(_ data: Data) -> Bool {
        data.count >= 12 && data.prefix(4) == Data("RIFF".utf8) && data.subdata(in: 8..<12) == Data("WEBP".utf8)
    }

    static func isPng(_ data: Data) -> Bool {
        data.count >= pngSignature.count && data.prefix(pngSignature.count) == pngSignature
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard data.count <= maximumSourceImageBytes else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumEdgePixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func fit(_ image: CGImage, longestEdge: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > longestEdge else { return image }
        let scale = Double(longestEdge) / Double(longest)
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func encode(_ image: CGImage, type: String) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
