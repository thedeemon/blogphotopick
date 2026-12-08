import Adwaita
import Foundation
import Testing
@testable import PhotoPick

@Test func outputNamesCarryAndPreserveTheDirectory() {
    #expect(JPEGExport.nextPath("/a.b/pic009.jpg") == "/a.b/pic010.jpg")
    #expect(JPEGExport.nextPath("pic99.jpeg") == "pid00.jpg")
    #expect(JPEGExport.nextPath("999.jpg") == "1000.jpg")
    #expect(JPEGExport.nextPath("旅行_99.jpg") == "旅行_100.jpg")
    #expect(JPEGExport.nextPath("pic07") == "pic08.jpg")
}

@MainActor
@Test func saveTextureAsQuality90JPEGAndProtectExistingFile() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("pic01.jpg")
    let texture = Texture(rgbaData: Array(repeating: [UInt8(220), 15, 5, 255], count: 12).flatMap { $0 },
                          width: 4, height: 3)
    let image = JPEGExport.Image(texture: texture)
    try image.write(to: url, overwrite: false)
    let jpeg = try Data(contentsOf: url)
    #expect(jpeg.starts(with: [0xff, 0xd8]))
    // libjpeg's quality-90 luminance quantization table begins with 3, 2, 2.
    #expect(jpeg.range(of: Data([0xff, 0xdb, 0, 67, 0, 3, 2, 2])) != nil)
    let decoded = try #require(PhotoLoader.render(url, settings: RenderSettings()))
    #expect(decoded.width == 4 && decoded.height == 3)
    #expect(abs(Int(decoded.rgba[0]) - 220) <= 3 && abs(Int(decoded.rgba[2]) - 5) <= 3)

    let existing = Data("previous file".utf8)
    try existing.write(to: url)
    #expect(throws: (any Error).self) { try image.write(to: url, overwrite: false) }
    #expect(try Data(contentsOf: url) == existing)
    try image.write(to: url, overwrite: true)
    #expect(try Data(contentsOf: url) == jpeg)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["pic01.jpg"])
}
