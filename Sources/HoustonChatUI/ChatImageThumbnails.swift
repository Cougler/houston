import HoustonChatEngine
import AppKit
import ImageIO

/// Thumbnails for chat images (`ChatImageBlock`). A transcript showed a
/// screenshot at most 320 x 240 but decoded the full bitmap (15-60 MB for
/// a Retina capture) on the main thread the first time a row appeared,
/// and cached up to 64 of them at full size. Now the row reads only the
/// image HEADER on main (its display size, so the row's height never
/// shifts), the bitmap is a <=640px thumbnail made off main, and the full
/// picture is decoded only for the lightbox.
public enum ChatImageThumbnails {
    /// The longest side a thumbnail is made at: 2x the 320pt display cap.
    public static let maxPixels = 640

    /// The picture's size in POINTS, the way `NSImage` reports it (pixel
    /// size scaled by the file's DPI, EXIF rotation applied), from the
    /// header alone. nil when ImageIO can't read it (an SVG, say).
    public static func headerSize(file path: String?, data: Data?) -> CGSize? {
        guard let source = makeSource(file: path, data: data),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0
        else { return nil }
        let dpiX = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let dpiY = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        var size = CGSize(
            width: width * 72 / (dpiX > 0 ? dpiX : 72),
            height: height * 72 / (dpiY > 0 ? dpiY : 72)
        )
        // EXIF orientations 5-8 are quarter turns: the picture's sides swap.
        if let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue,
           (5...8).contains(orientation) {
            size = CGSize(width: size.height, height: size.width)
        }
        return size
    }

    /// A thumbnail, decoded at most `maxPixels` on its longest side. Call
    /// off the main thread.
    public nonisolated static func thumbnail(file path: String?, data: Data?) -> CGImage? {
        guard let source = makeSource(file: path, data: data) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated private static func makeSource(file path: String?, data: Data?) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if let path {
            return CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options)
        }
        if let data {
            return CGImageSourceCreateWithData(data as CFData, options)
        }
        return nil
    }
}
