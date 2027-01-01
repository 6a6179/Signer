import CoreGraphics
import Foundation
import ImageIO

/// Makes small pictures out of large ones. That takes as much memory as the large one has pixels, so it does one after
/// the other.
public actor Thumbnailer {
    public static let shared = Thumbnailer()

    /// What apps and repos use. The system can read many more, and each of those is another way to get at Signer.
    private static let kinds: Set = [
        "public.png", "public.jpeg", "org.webmproject.webp", "com.compuserve.gif", "public.heic", "public.heif",
        "public.avif",
    ]
    /// More than any screen has. A file of one megabyte can claim to have hundreds of times as many.
    private static let mostPixels = 25_000_000

    /// `length` is for the longer side, in pixels. Nil when there is no picture in the file, or one that is too large.
    public func thumbnail(of file: Data, length: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil),
              let kind = CGImageSourceGetType(source) as String?, Self.kinds.contains(kind),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Self.mostPixels / height
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: length,
        ] as [CFString: Any] as CFDictionary)
    }
}
