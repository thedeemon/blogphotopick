import Adwaita
import CVips
import Foundation
import Glibc

enum JPEGExport {
    // Blogsort uses the alphanumeric successor of the filename stem.
    static func nextPath(_ path: String) -> String {
        let nameStart = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        let name = path[nameStart...]
        let stem = name.prefix(upTo: name.lastIndex(of: ".") ?? path.endIndex)
        var bytes = Array(stem.utf8)
        var carry: UInt8 = 0
        for i in bytes.indices.reversed() {
            switch bytes[i] {
            case 57: bytes[i] = 48; carry = 49  // 9 -> 0
            case 90: bytes[i] = 65; carry = 65  // Z -> A
            case 122: bytes[i] = 97; carry = 97 // z -> a
            case 48...56, 65...89, 97...121:
                bytes[i] += 1
                carry = 0
            default:
                // Start a suffix on punctuation, or grow a suffix separated
                // from its prefix so that a full sequence cannot wrap to 00.
                bytes.insert(carry == 0 ? 49 : carry, at: i + 1)
                carry = 0
            }
            if carry == 0 { break }
        }
        if carry != 0 { bytes.insert(carry, at: 0) }
        if bytes.isEmpty { bytes.append(49) }
        return String(path[..<nameStart]) + String(decoding: bytes, as: UTF8.self) + ".jpg"
    }

    struct Image: Sendable {
        let width: Int
        let height: Int
        let rgb: Data

        @MainActor init(texture: Texture) {
            width = texture.width
            height = texture.height
            let stride = width * 3
            var bytes = Data(count: stride * height)
            let downloader = gdk_texture_downloader_new(texture.opaquePointer)!
            defer { gdk_texture_downloader_free(downloader) }
            gdk_texture_downloader_set_format(downloader, GDK_MEMORY_R8G8B8)
            bytes.withUnsafeMutableBytes {
                gdk_texture_downloader_download_into(downloader, $0.baseAddress!, UInt(stride))
            }
            rgb = bytes
        }

        func write(to destination: URL, overwrite: Bool) throws {
            let directory = destination.deletingLastPathComponent()
            var template = Array(directory.appendingPathComponent(".photopick-XXXXXX").path.utf8CString)
            let fd = mkstemp(&template)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(fd)
            let temp = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            defer { unlink(temp) }

            guard PhotoLoader.initialized else { throw CocoaError(.fileWriteUnknown) }
            let encoded = rgb.withUnsafeBytes { buffer in
                photopick_write_jpeg(buffer.baseAddress, buffer.count, Int32(width), Int32(height), temp)
            }
            guard encoded == 0 else { throw CocoaError(.fileWriteUnknown) }

            var error: UnsafeMutablePointer<GError>?
            let source = g_file_new_for_path(temp)!, target = g_file_new_for_path(destination.path)!
            defer {
                g_object_unref(UnsafeMutableRawPointer(source))
                g_object_unref(UnsafeMutableRawPointer(target))
            }
            let flags: GFileCopyFlags = overwrite ? .FILE_COPY_OVERWRITE : []
            guard g_file_move(source, target, flags, nil, nil, nil, &error) != 0 else {
                throw GLibError(consuming: error!)
            }
        }
    }
}
