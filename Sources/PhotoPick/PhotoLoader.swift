import Adwaita
import Foundation
import CVips
import PhotoPixels
import Synchronization

enum PhotoLoader {
    private static let initialized: Bool = {
        guard vips_init("PhotoPick") == 0 else { return false }
        // PhotoPick owns the thumbnail cache. Release decoder pipelines after each read.
        vips_cache_set_max(0)
        return true
    }()

    struct Photo {
        let texture: Texture
        let timestamp: String?
    }

    struct Pixels: Sendable {
        var rgba: [UInt8]
        let width: Int
        let height: Int
        let timestamp: String?
    }

    // A single pre-levels bitmap, as in Blogsort. Size is part of the key so
    // changing output dimensions cannot resurrect an older-sized preview.
    private struct GeometryCache: Sendable {
        let url: URL
        let settings: RenderSettings
        let pixels: Pixels
    }
    private static let geometryCache = Mutex<GeometryCache?>(nil)

    // Decode and orient the photo on a worker. Only texture creation and widget
    // updates run on GTK's main loop.
    static func load(_ url: URL, settings: RenderSettings?,
                     completion: @escaping @MainActor (Photo?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let pixels = render(url, settings: settings)
            MainContext.idle {
                completion(pixels.map {
                    Photo(texture: Texture(rgbaData: $0.rgba, width: $0.width, height: $0.height),
                          timestamp: $0.timestamp)
                })
            }
        }
    }

    static func render(_ url: URL, settings: RenderSettings?) -> Pixels? {
        guard let settings else { return decode(url, settings: nil) }
        let state = settings.state
        guard state.levelsChanged else { return decode(url, settings: settings) }
        let cached = geometryCache.withLock { cache -> Pixels? in
            guard let cache, cache.url == url, cache.settings.size == settings.size,
                  state.hasSameGeometry(as: cache.settings.state) else { return nil }
            return cache.pixels
        }
        guard var pixels = cached ?? decode(url, settings: settings) else { return nil }
        if cached == nil {
            geometryCache.withLock { $0 = GeometryCache(url: url, settings: settings, pixels: pixels) }
        }
        pp_levels(&pixels.rgba, Int32(pixels.width), Int32(pixels.height), state.autoLevel, state.gamma)
        return pixels
    }

    private static func decode(_ url: URL, settings: RenderSettings?) -> Pixels? {
        var width: Int32 = 0
        var height: Int32 = 0
        var timestamp: UnsafeMutablePointer<CChar>?
        guard initialized, let data = photopick_decode(url.path, settings == nil ? 256 : 0,
                                                       &width, &height, &timestamp) else { return nil }
        var image = PPImage(data: data, width: width, height: height)
        defer {
            g_free(image.data)
            g_free(timestamp)
        }
        if let settings {
            let state = settings.state
            let bounds = state.crop.map { [$0.left, $0.top, $0.right, $0.bottom] } ?? []
            let rendered = bounds.withUnsafeBufferPointer { coordinates in
                pp_geometry(&image, Int32(state.quarterTurns & 3), state.angle,
                            coordinates.isEmpty ? nil : coordinates.baseAddress,
                            settings.size.width, settings.size.height)
            }
            guard rendered else { return nil }
        }
        let bytes = UnsafeBufferPointer(start: image.data, count: Int(image.width) * Int(image.height) * 4)
        return Pixels(rgba: Array(bytes), width: Int(image.width), height: Int(image.height),
                      timestamp: timestamp.map { String(cString: $0) })
    }
}
