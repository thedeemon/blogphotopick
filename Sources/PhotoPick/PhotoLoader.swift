import Adwaita
import Foundation
import CVips
import Synchronization

enum PhotoLoader {
    static let initialized: Bool = {
        guard vips_init("PhotoPick") == 0 else { return false }
        // PhotoPick owns the thumbnail cache. Release decoder pipelines after each read.
        vips_cache_set_max(0)
        return true
    }()

    struct Photo {
        let texture: Texture
        let timestamp: String?
    }

    final class DecodedImage: Sendable {
        let url: URL
        private let original = Mutex<ImagePixels?>(nil)

        init(_ url: URL) {
            self.url = url
        }

        func pixels() -> ImagePixels? {
            original.withLock { cached in
                if let cached { return cached }
                cached = readPixels(url, maxSide: 0)
                return cached
            }
        }
    }

    // A single pre-levels bitmap, as in Blogsort. Size is part of the key so
    // changing output dimensions cannot resurrect an older-sized preview.
    private struct GeometryCache: Sendable {
        let url: URL
        let settings: RenderSettings
        let pixels: ImagePixels
    }
    private static let geometryCache = Mutex<GeometryCache?>(nil)

    // Decode and orient the photo on a worker. Only texture creation and widget
    // updates run on GTK's main loop.
    static func load(_ source: DecodedImage, settings: RenderSettings?,
                     completion: @escaping @MainActor (Photo?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let pixels = render(source, settings: settings)
            MainContext.idle {
                completion(pixels.map {
                    Photo(texture: Texture(rgbaData: $0.rgba, width: $0.width, height: $0.height),
                          timestamp: $0.timestamp)
                })
            }
        }
    }

    static func render(_ url: URL, settings: RenderSettings?) -> ImagePixels? {
        render(DecodedImage(url), settings: settings)
    }

    static func render(_ source: DecodedImage, settings: RenderSettings?) -> ImagePixels? {
        let url = source.url
        guard let settings else { return readPixels(url, maxSide: 256) }
        let state = settings.state
        guard state.levelsChanged else { return applyGeometry(source, settings: settings) }
        let cached = geometryCache.withLock { cache -> ImagePixels? in
            guard let cache, cache.url == url, cache.settings.size == settings.size,
                  state.hasSameGeometry(as: cache.settings.state) else { return nil }
            return cache.pixels
        }
        guard var pixels = cached ?? applyGeometry(source, settings: settings) else { return nil }
        if cached == nil {
            geometryCache.withLock { $0 = GeometryCache(url: url, settings: settings, pixels: pixels) }
        }
        pixels.applyLevels(automatic: state.autoLevel, gamma: state.gamma)
        return pixels
    }

    private static func applyGeometry(_ source: DecodedImage, settings: RenderSettings) -> ImagePixels? {
        guard var pixels = source.pixels(), pixels.applyGeometry(settings) else { return nil }
        return pixels
    }

    private static func readPixels(_ url: URL, maxSide: Int32) -> ImagePixels? {
        timedPixelOperation("readPixels (\(url.lastPathComponent))") {
            decode(url, maxSide: maxSide)
        }
    }

    private static func decode(_ url: URL, maxSide: Int32) -> ImagePixels? {
        var width: Int32 = 0
        var height: Int32 = 0
        var timestamp: UnsafeMutablePointer<CChar>?
        guard initialized, let data = photopick_decode(url.path, maxSide, &width, &height, &timestamp) else {
            return nil
        }
        defer {
            g_free(data)
            g_free(timestamp)
        }
        let bytes = UnsafeBufferPointer(start: data, count: Int(width) * Int(height) * 4)
        return ImagePixels(rgba: Array(bytes), width: Int(width), height: Int(height),
                           timestamp: timestamp.map { String(cString: $0) })
    }
}
