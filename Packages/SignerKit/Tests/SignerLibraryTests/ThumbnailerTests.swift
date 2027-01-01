import Foundation
import ImageIO
import SignerLibrary
import Testing

struct ThumbnailerTests {
    /// All black, with one bit for each pixel. Hundreds of megapixels fit into a small file that way.
    private func png(width: Int, height: Int) throws -> Data {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        func chunk(_ name: String, _ contents: Data) -> Data {
            let body = Data(name.utf8) + contents
            var sum = UInt32.max
            for byte in body {
                sum ^= UInt32(byte)
                for _ in 0 ..< 8 { sum = sum >> 1 ^ (sum & 1 == 1 ? 0xEDB8_8320 : 0) }
            }
            return number(contents.count) + body + number(Int(~sum))
        }
        let count = ((width + 7) / 8 + 1) * height
        let pixels = try Data([0x78, 0x9C]) + (Data(count: count) as NSData).compressed(using: .zlib)
            + number((count % 65521) << 16 | 1)
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            + chunk("IHDR", number(width) + number(height) + Data([1, 0, 0, 0, 0])) + chunk("IDAT", pixels)
            + chunk("IEND", Data())
    }

    private func picture(_ kind: String, _ properties: [CFString: Any] = [:]) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let output = NSMutableData(), image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithData(output, kind as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test(arguments: ["public.png", "public.jpeg", "com.compuserve.gif", "public.heic", "public.avif"])
    func makesPicturesSmall(kind: String) async throws {
        let small = try #require(await Thumbnailer.shared.thumbnail(of: picture(kind), length: 100))
        #expect(small.width == 100 && small.height == 50)
    }

    /// Phones store photos as the sensor sees them, with a note about which side is up.
    @Test func turnsPhotosTheRightWay() async throws {
        let photo = try picture("public.jpeg", [kCGImagePropertyOrientation: 6])
        let small = try #require(await Thumbnailer.shared.thumbnail(of: photo, length: 100))
        #expect(small.width == 50 && small.height == 100)
    }

    /// The system reads this kind and does not write it, so here is one pixel of it.
    @Test func readsWebP() async throws {
        let pixel = try #require(Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA=="))
        #expect(await Thumbnailer.shared.thumbnail(of: pixel, length: 100)?.width == 1)
    }

    /// Making a picture smaller first takes all of its pixels, and a phone does not have space for that many.
    @Test func refusesHugePictures() async throws {
        #expect(try await Thumbnailer.shared.thumbnail(of: png(width: 5000, height: 5000), length: 100)?.width == 100)
        #expect(try await Thumbnailer.shared.thumbnail(of: png(width: 5001, height: 5000), length: 100) == nil)
        #expect(try await Thumbnailer.shared.thumbnail(of: png(width: 100_000, height: 1000), length: 100) == nil)
    }

    @Test func refusesEverythingElse() async throws {
        #expect(try await Thumbnailer.shared.thumbnail(of: picture("public.tiff"), length: 100) == nil)
        #expect(await Thumbnailer.shared.thumbnail(of: Data("junk".utf8), length: 100) == nil)
        #expect(await Thumbnailer.shared.thumbnail(of: Data(), length: 100) == nil)
        #expect(try await Thumbnailer.shared.thumbnail(of: png(width: 100, height: 100).prefix(20), length: 100) == nil)
    }
}
