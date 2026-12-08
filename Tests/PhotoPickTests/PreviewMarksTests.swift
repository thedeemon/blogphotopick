import Foundation
import Testing
@testable import PhotoPick

@Test func cropDragUsesTwoDistinctCornersAndAdjustsNearestInDisplayPixels() {
    var pair = MarkPair()
    let frame = CGRect(x: 0, y: 40, width: 400, height: 100)
    let a = CGPoint(x: 100, y: 65), b = CGPoint(x: 300, y: 115)
    pair.place(a, in: frame)
    pair.place(a, in: frame)
    #expect(pair.positions(in: frame) == [a])
    pair.place(b, in: frame)
    let moved = CGPoint(x: 140, y: 115)
    pair.place(moved, in: frame)
    #expect(pair.positions(in: frame) == [moved, b])
    let resized = CGRect(x: 20, y: 0, width: 800, height: 200)
    #expect(pair.positions(in: resized) == [CGPoint(x: 300, y: 150), CGPoint(x: 620, y: 150)])
}
