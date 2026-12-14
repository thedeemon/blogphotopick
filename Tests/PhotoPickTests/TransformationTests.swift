import Foundation
import Testing
@testable import PhotoPick

@Test func historyMatchesBlogsortStateTransitions() {
    var edits = Transformations()
    let outer = CropBounds(left: 0.25, top: 0, right: 0.75, bottom: 1)
    let inner = CropBounds(left: 0.5, top: 0.5, right: 1, bottom: 1)
    edits.apply(.crop(outer))
    edits.apply(.gamma(0.0625))
    edits.apply(.autoLevel)
    let repeated = edits.apply(.autoLevel)
    #expect(!repeated)
    edits.apply(.crop(inner))
    #expect(edits.current.crop == CropBounds(left: 0.5, top: 0.5, right: 0.75, bottom: 1))
    #expect(!edits.current.autoLevel && edits.current.gamma == 1.0625)
    edits.apply(.undo)
    #expect(edits.current.crop == outer && edits.current.autoLevel)
    edits.apply(.turn(3))
    #expect(edits.current.crop == nil && edits.current.quarterTurns == 3)
    edits.apply(.horizon(0.125))
    #expect(edits.current.quarterTurns == 0 && edits.current.angle == 0.125 + 3 * (.pi / 2))
    edits.apply(.turn(1))
    #expect(edits.current.angle == 0.125 + 2 * .pi)
    let tooDark = edits.apply(.gamma(-2))
    #expect(!tooDark)
    edits.apply(.undoAll)
    #expect(edits.current == State() && !edits.apply(.undo))
}

private func withPPM(width: Int, height: Int, rgb: [UInt8], check: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ppm")
    var data = Data("P6\n\(width) \(height)\n255\n".utf8)
    data.append(contentsOf: rgb)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try check(url)
}

private func pixels(_ url: URL, state: State = State(), width: Int32 = 1920, height: Int32 = 1200) throws -> ImagePixels {
    let settings = RenderSettings(state: state, size: OutputSize(width: width, height: height))
    return try #require(PhotoLoader.render(url, settings: settings))
}

private func red(_ pixels: ImagePixels) -> [UInt8] {
    stride(from: 0, to: pixels.rgba.count, by: 4).map { pixels.rgba[$0] }
}

@Test func quarterTurnsCropAndBlogResizeUseSourcePixels() throws {
    let values: [UInt8] = [0,1,2,3, 10,11,12,13, 20,21,22,23, 30,31,32,33]
    try withPPM(width: 4, height: 4, rgb: values.flatMap { [$0,$0,$0] }) { url in
        let original = try pixels(url)
        #expect(original.width == 4 && original.height == 4 && red(original) == values)
        let small = try pixels(url, width: 2, height: 2)
        #expect(red(small) == [5, 7, 20, 22])
        let crop = CropBounds(left: 0.25, top: 0, right: 0.75, bottom: 0.5)
        #expect(try red(pixels(url, state: State(quarterTurns: 1, crop: crop))) == [13,23,12,22])
        #expect(try red(pixels(url, state: State(quarterTurns: 3, crop: crop))) == [20,10,21,11])
        #expect(try red(pixels(url, state: State(quarterTurns: 2))) == Array(values.reversed()))
    }
    let gradient = (0..<15).map { UInt8($0 * 10) }
    try withPPM(width: 5, height: 3, rgb: gradient.flatMap { [$0,$0,$0] }) { url in
        let fractional = try pixels(url, width: 3, height: 3)
        #expect(fractional.width == 3 && fractional.height == 1)
        #expect(red(fractional) == [3, 20, 30])
    }
}

@Test func editsReuseOriginalPixelsAfterSourceFileIsRemoved() throws {
    try withPPM(width: 3, height: 1, rgb: [10,10,10, 20,20,20, 30,30,30]) { url in
        let source = PhotoLoader.DecodedImage(url)
        let small = RenderSettings(state: State(), size: OutputSize(width: 1, height: 1))
        let preview = try #require(PhotoLoader.render(source, settings: small))
        #expect(preview.width == 1)
        try FileManager.default.removeItem(at: url)

        let rotated = RenderSettings(state: State(quarterTurns: 2))
        let edited = try #require(PhotoLoader.render(source, settings: rotated))
        #expect(red(edited) == [30, 20, 10])
        let restored = try #require(PhotoLoader.render(source, settings: RenderSettings()))
        #expect(red(restored) == [10, 20, 30])
    }
}

@Test func fineRotationMatchesBlogsortInscribedRectangleAndSampling() throws {
    let rgb: [UInt8] = (0..<768).flatMap { i in
        let v = UInt8(((i % 32)*7 + (i / 32)*19) % 256)
        return [v, v, v]
    }
    try withPPM(width: 32, height: 24, rgb: rgb) { url in
        let output = try pixels(url, state: State(angle: atan2(3.0, 20.0)))
        #expect(output.width == 28 && output.height == 18)
        let r = red(output)
        #expect(r[0] == 43 && r[3*28+7] == 165 && r.last == 96)
    }
}

@Test func levelsUseOneRGBRangeThenGammaWithoutCompounding() throws {
    try withPPM(width: 2, height: 1, rgb: [10,30,50, 20,40,60]) { url in
        let both = State(autoLevel: true, gamma: 2)
        #expect(try pixels(url, state: both).rgba == [0,161,228,255, 114,197,255,255])
        #expect(try pixels(url, state: State(autoLevel: true)).rgba == [0,102,204,255, 51,153,255,255])
        let smaller = try pixels(url, state: both, width: 1, height: 1)
        #expect(smaller.width == 1 && smaller.rgba == [0,179,255,255])
    }
}

@Test func staleRendersCannotReplaceEditedOrResizedPreviews() throws {
    var requests = PhotoRequests<Int>()
    requests.openFolder(count: 3)
    requests.select(1)
    let beforeEdit = requests.nextJob()
    let old = try #require(beforeEdit)
    requests.invalidatePreview(1)
    let afterEdit = requests.nextJob()
    let edited = try #require(afterEdit)
    _ = requests.finish(old, image: 1)
    #expect(requests.selectedPreview == nil)
    _ = requests.finish(edited, image: 2)
    #expect(requests.selectedPreview?.image == 2)
    let beforeResize = requests.nextJob()
    let neighbor = try #require(beforeResize)
    requests.invalidateOutputSize()
    requests.select(neighbor.index)
    _ = requests.finish(neighbor, image: 1)
    #expect(requests.selectedPreview == nil)
}
