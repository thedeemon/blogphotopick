import Adwaita
import Foundation
import CVips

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

    private struct Pixels: Sendable {
        let rgba: [UInt8]
        let width: Int
        let height: Int
        let timestamp: String?
    }

    // Decode and orient the photo on a worker. Only texture creation and widget
    // updates run on GTK's main loop.
    static func load(_ url: URL, maxSide: Int32,
                     completion: @escaping @MainActor (Photo?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let pixels = decode(url, maxSide: maxSide)
            MainContext.idle {
                completion(pixels.map {
                    Photo(texture: Texture(rgbaData: $0.rgba, width: $0.width, height: $0.height),
                          timestamp: $0.timestamp)
                })
            }
        }
    }

    private static func decode(_ url: URL, maxSide: Int32) -> Pixels? {
        var width: Int32 = 0
        var height: Int32 = 0
        var timestamp: UnsafeMutablePointer<CChar>?
        guard initialized, let data = photopick_decode(url.path, maxSide, &width, &height, &timestamp) else { return nil }
        defer {
            g_free(data)
            g_free(timestamp)
        }
        let bytes = UnsafeBufferPointer(start: data, count: Int(width) * Int(height) * 4)
        return Pixels(rgba: Array(bytes), width: Int(width), height: Int(height),
                      timestamp: timestamp.map { String(cString: $0) })
    }
}
