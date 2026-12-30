import AppKit
import ImageIO

/// Downscaled previews of shelf images; full-size screenshots are too heavy to draw in a grid.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 60
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()
    private static var inFlight: [URL: Task<NSImage?, Never>] = [:]
    private static let maxPixels = 640

    static func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    static func evict(_ urls: [URL]) {
        for url in urls {
            cache.removeObject(forKey: url as NSURL)
            inFlight.removeValue(forKey: url)?.cancel()
        }
    }

    static func clearCache() {
        cache.removeAllObjects()
    }

    static func load(_ url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        if let existing = inFlight[url] { return await existing.value }
        let maxPixels = maxPixels
        let task = Task<NSImage?, Never> {
            let decoded = await Task.detached { () -> (CGImage, Int)? in
                guard !Task.isCancelled,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return (cg, cg.bytesPerRow * cg.height)
            }.value
            guard !Task.isCancelled, let (cg, cost) = decoded else { return nil }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            cache.setObject(image, forKey: url as NSURL, cost: cost)
            return image
        }
        inFlight[url] = task
        let result = await task.value
        inFlight.removeValue(forKey: url)
        return result
    }
}
