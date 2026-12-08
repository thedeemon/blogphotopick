import Foundation

struct BrowserSettings: Codable {
    var inputFolder = NSHomeDirectory() + "/Pictures"
    var outputPath = NSHomeDirectory() + "/Pictures/pic01.jpg"
    var outputSize = OutputSize()

    private static var fileURL: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let directory = base.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent("photopick/settings.json")
    }

    static func load() -> Self {
        do {
            var settings = try JSONDecoder().decode(Self.self, from: Data(contentsOf: fileURL))
            if settings.outputSize.width <= 0 || settings.outputSize.height <= 0 {
                settings.outputSize = OutputSize()
            }
            return settings
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        } catch {
            logError("read", error)
            return Self()
        }
    }

    func save() {
        let url = Self.fileURL
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(self).write(to: url, options: .atomic)
        } catch {
            Self.logError("save", error)
        }
    }

    private static func logError(_ action: String, _ error: Error) {
        let message = "PhotoPick could not \(action) \(fileURL.path): \(error.localizedDescription)\n"
        FileHandle.standardError.write(Data(message.utf8))
    }
}
