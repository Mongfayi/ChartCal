import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// File level helpers for the batch UI.
enum PhotoIO {
    static let exts: Set<String> = ["dng", "raw", "arw", "cr2", "cr3", "nef", "raf", "orf", "rw2",
                                    "srw", "pef", "tif", "tiff", "jpg", "jpeg", "png", "heic",
                                    "heif", "mos", "mrw", "dcr", "kdc", "3fr", "fff", "iiq"]

    static let contentTypes: [UTType] = {
        var t: [UTType] = [.jpeg, .tiff, .png, .heic]
        t += exts.compactMap { UTType(filenameExtension: $0) }
        return Array(Set(t))
    }()

    static func isSupported(_ url: URL) -> Bool {
        exts.contains(url.pathExtension.lowercased())
    }

    static func pixelSize(_ url: URL) -> CGSize {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return .zero }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swap = o >= 5 && o <= 8
        return swap ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func thumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
