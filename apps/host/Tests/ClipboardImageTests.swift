import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CadenzaHost

struct ClipboardImageTests {
    private func pngData(edge: Int = 16) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func aLargeImageIsFittedToTheWireEdgeAndStaysPng() throws {
        let png = try pngData(edge: 3000)
        let wire = try #require(ClipboardImageCodec.pngForWire(png))
        #expect(ClipboardImageCodec.isPng(wire))
        #expect(wire.count <= ClipboardSyncPayload.maximumImageBytes)

        let source = try #require(CGImageSourceCreateWithData(wire as CFData, nil))
        let fitted = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(fitted.width, fitted.height) == ClipboardImageCodec.maximumEdgePixels)
    }

    @Test func anImagePayloadValidatesOnlyWhenItsDigestAndBytesMatch() throws {
        let png = try #require(ClipboardImageCodec.pngForWire(try pngData()))
        let clip = ClipboardSyncPayload(
            png: png, clipId: "00000000-0000-4000-8000-000000000041",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)

        #expect(try clip.validated() == clip)

        var tampered = clip
        tampered.payload = Data("\u{89}PNG-not-really".utf8).base64EncodedString()
        #expect(throws: (any Error).self) { try tampered.validated() }
    }

    @Test func anImageOverTwoMegabytesOrWithoutAnImageSignatureIsRefused() throws {
        let oversize = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(count: 2_100_000)
        let big = ClipboardSyncPayload(
            png: oversize, clipId: "00000000-0000-4000-8000-000000000043",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)
        #expect(throws: (any Error).self) { try big.validated() }

        let notAnImage = ClipboardSyncPayload(
            png: Data("plain text".utf8), clipId: "00000000-0000-4000-8000-000000000044",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)
        #expect(throws: (any Error).self) { try notAnImage.validated() }
    }
}
