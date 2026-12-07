import Adwaita
import Foundation
import CVips

enum PhotoLoader {
    private static let initialized: Bool = {
        guard vips_init("PhotoPick") == 0 else { return false }
        // The viewport owns the thumbnail cache. Release decoder pipelines after each read.
        vips_cache_set_max(0)
        return true
    }()

    private struct Pixels: Sendable {
        let rgba: [UInt8]
        let width: Int
        let height: Int
    }

    // Decode and orient the photo on a worker. Only texture creation and widget
    // updates run on GTK's main loop.
    static func load(_ url: URL, maxSide: Int32,
                     completion: @escaping @MainActor (Texture?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let pixels = decode(url, maxSide: maxSide)
            MainContext.idle {
                completion(pixels.map { Texture(rgbaData: $0.rgba, width: $0.width, height: $0.height) })
            }
        }
    }

    private static func decode(_ url: URL, maxSide: Int32) -> Pixels? {
        var width: Int32 = 0
        var height: Int32 = 0
        guard initialized, let data = photopick_decode(url.path, maxSide, &width, &height) else { return nil }
        defer { g_free(data) }
        let bytes = UnsafeBufferPointer(start: data, count: Int(width) * Int(height) * 4)
        return Pixels(rgba: Array(bytes), width: Int(width), height: Int(height))
    }
}
