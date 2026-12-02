import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CadenzaHost

struct ClipboardImageTests {
    private func pngData(edge: Int = 16, noisy: Bool = false) throws -> Data {
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: edge * edge * 4)
        defer { pixels.deallocate() }
        if noisy {
            var state: UInt32 = 0x00C0_FFEE
            for offset in stride(from: 0, to: edge * edge * 4, by: 4) {
                state = 1_664_525 &* state &+ 1_013_904_223
                pixels[offset] = UInt8(truncatingIfNeeded: state >> 24)
                state = 1_664_525 &* state &+ 1_013_904_223
                pixels[offset + 1] = UInt8(truncatingIfNeeded: state >> 24)
                state = 1_664_525 &* state &+ 1_013_904_223
                pixels[offset + 2] = UInt8(truncatingIfNeeded: state >> 24)
                pixels[offset + 3] = 255
            }
        }
        let context = try #require(
            CGContext(
                data: pixels, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !noisy {
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
        }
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

    @Test func aHighEntropyImageIsReducedUntilItsCompleteFrameFits() throws {
        let png = try pngData(edge: ClipboardImageCodec.maximumEdgePixels, noisy: true)
        let wire = try #require(ClipboardImageCodec.pngForWire(png))
        let clip = ClipboardSyncPayload(
            png: wire, clipId: "00000000-0000-4000-8000-000000000041",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)
        let frame = try Wire.encode(Frame(type: "clipboard.sync", clipboard: clip))

        #expect(wire.count <= ClipboardSyncPayload.maximumImageBytes)
        #expect(frame.count <= Wire.maximumMessageBytes)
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

    @Test func anImageOverTheFrameBudgetOrWithoutAnImageSignatureIsRefused() throws {
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let oversize = signature + Data(count: ClipboardSyncPayload.maximumImageBytes + 1 - signature.count)
        let big = ClipboardSyncPayload(
            png: oversize, clipId: "00000000-0000-4000-8000-000000000043",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)
        #expect(throws: (any Error).self) { try big.validated() }

        let notAnImage = ClipboardSyncPayload(
            png: Data("plain text".utf8), clipId: "00000000-0000-4000-8000-000000000044",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)
        #expect(throws: (any Error).self) { try notAnImage.validated() }
    }

    @Test func theMaximumImagePayloadLeavesRoomForItsFrameEnvelope() throws {
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let png = signature + Data(count: ClipboardSyncPayload.maximumImageBytes - signature.count)
        let clip = ClipboardSyncPayload(
            png: png, clipId: "00000000-0000-4000-8000-000000000041",
            originDeviceId: "00000000-0000-4000-8000-000000000042", timestampMs: 1)

        #expect(try clip.validated() == clip)
        #expect(try Wire.encode(Frame(type: "clipboard.sync", clipboard: clip)).count <= Wire.maximumMessageBytes)
    }
}
