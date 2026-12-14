import Foundation

func timedPixelOperation<Result>(_ name: String, _ operation: () -> Result) -> Result {
    // let start = DispatchTime.now().uptimeNanoseconds
    let result = operation()
    // let elapsed = DispatchTime.now().uptimeNanoseconds - start
    // let milliseconds = String(format: "%.3f", Double(elapsed) / 1_000_000)
    // print("\(name) \(milliseconds) ms")
    return result
}

/// Straight, 8-bit RGBA pixels in row-major order.
struct ImagePixels: Sendable {
    var rgba: [UInt8]
    let width: Int
    let height: Int
    let timestamp: String?

    mutating func applyGeometry(_ settings: RenderSettings) -> Bool {
        let state = settings.state
        let turns = state.quarterTurns & 3
        if turns != 0 {
            self = timedPixelOperation("applyGeometry.quarterTurned") { quarterTurned(turns) }
        }
        if state.angle != 0 {
            let rotated = timedPixelOperation("applyGeometry.fineRotated") { fineRotated(state.angle) }
            guard let rotated else { return false }
            self = rotated
        }
        if let bounds = state.crop {
            let result = timedPixelOperation("applyGeometry.cropped") { cropped(to: bounds) }
            guard let result else { return false }
            self = result
        }
        self = timedPixelOperation("applyGeometry.resized") { resized(to: settings.size) }
        return true
    }

    private func quarterTurned(_ turns: Int) -> Self {
        let w = turns == 2 ? width : height
        let h = turns == 2 ? height : width
        var result = [UInt8](repeating: 0, count: rgba.count)
        for y in 0..<h {
            for x in 0..<w {
                let source: Int
                switch turns {
                case 1: source = x * width + width - 1 - y
                case 2: source = (height - 1 - y) * width + width - 1 - x
                default: source = (height - 1 - x) * width + y
                }
                let dest = (y * w + x) * 4
                for ch in 0..<4 { result[dest + ch] = rgba[source * 4 + ch] }
            }
        }
        return Self(rgba: result, width: w, height: h, timestamp: timestamp)
    }

    private struct Point {
        let x, y: Int
        var opposite: Self { Self(x: -x, y: -y) }

        func inside(_ corners: [Self]) -> Bool {
            var firstSign = 0
            for i in corners.indices {
                let a = corners[i], b = corners[(i + 1) % 4]
                let cross = (x - a.x) * (b.y - a.y) - (y - a.y) * (b.x - a.x)
                if i > 0 && cross.signum() != firstSign { return false }
                firstSign = cross.signum()
            }
            return true
        }
    }

    private func fineRotated(_ angle: Double) -> Self? {
        let cx = Double(width / 2), cy = Double(height / 2)
        let c = cos(angle), s = sin(angle)
        let a = Point(x: Int(cx*c - cy*s), y: Int(cx*s + cy*c))
        let b = width >= height
            ? Point(x: Int(-cx*c - cy*s), y: Int(-cx*s + cy*c))
            : Point(x: Int(cx*c + cy*s), y: Int(cx*s - cy*c))
        let corners = [a, b, a.opposite, b.opposite]
        var bx = 0, by = 0
        // Blogsort samples 100 edge positions and truncates both terms individually.
        for t in 0..<100 {
            let x = t * a.x / 100 + (100 - t) * b.x / 100
            let y = t * a.y / 100 + (100 - t) * b.y / 100
            if abs(x * y) > bx * by && Point(x: x, y: -y).inside(corners) {
                bx = abs(x)
                by = abs(y)
            }
        }
        guard bx > 0, by > 0 else { return nil }
        let w = 2 * bx, h = 2 * by
        var result = [UInt8](repeating: 0, count: w * h * 4)
        let unit = Double(1 << 24)
        let dx = Int(c * unit), dy = Int(s * unit)
        for y in 0..<h {
            let row = Double(y - by)
            var sx = Int((-Double(bx) * c - row * s + cx) * unit)
            var sy = Int((-Double(bx) * s + row * c + cy) * unit)
            for x in 0..<w {
                let ix = max(0, sx >> 24), iy = max(0, sy >> 24)
                let dest = (y * w + x) * 4
                if ix >= width - 1 || iy >= height - 1 {
                    for ch in 0..<4 { result[dest + ch] = rgba[rgba.count - 4 + ch] }
                } else {
                    let kx = (sx >> 16) & 255, ky = (sy >> 16) & 255
                    let top = (iy * width + ix) * 4, bottom = top + width * 4
                    for ch in 0..<4 {
                        let upper = Int(rgba[top + ch]) * (256 - kx) + Int(rgba[top + 4 + ch]) * kx
                        let lower = Int(rgba[bottom + ch]) * (256 - kx) + Int(rgba[bottom + 4 + ch]) * kx
                        result[dest + ch] = UInt8((upper * (256 - ky) + lower * ky) >> 16)
                    }
                }
                sx += dx
                sy += dy
            }
        }
        return Self(rgba: result, width: w, height: h, timestamp: timestamp)
    }

    private func cropped(to crop: CropBounds) -> Self? {
        let left = Int(crop.left * Double(width)), right = Int(crop.right * Double(width))
        let top = Int(crop.top * Double(height)), bottom = Int(crop.bottom * Double(height))
        guard left >= 0, top >= 0, right <= width, bottom <= height,
              right > left, bottom > top else { return nil }
        let w = right - left, h = bottom - top
        var result: [UInt8] = []
        result.reserveCapacity(w * h * 4)
        for y in top..<bottom {
            let start = (y * width + left) * 4
            result.append(contentsOf: rgba[start..<(start + w * 4)])
        }
        return Self(rgba: result, width: w, height: h, timestamp: timestamp)
    }

    /// Precomputed source interval and 8-bit area weights for one destination sample.
    private struct Span {
        let first, last, firstWeight, middleWeight, lastWeight: Int

        static func axis(source: Int, destination: Int) -> [Self] {
            // Match the precision used by the original long-double resizer.
            let ratio = CLongDouble(source) / CLongDouble(destination)
            let middleWeight = Int(256 / ratio + 0.5)
            return (0..<destination).map { i in
                let start = CLongDouble(i) * ratio
                let first = Int(start), end = Int(CLongDouble(i + 1) * ratio)
                let middle = (end - first - 1) * middleWeight
                let left = min(Int((1 - (start - CLongDouble(first))) / ratio * 256 + 0.5), 256 - middle)
                // Blogsort uses just the first source sample for the last row/column.
                return Self(first: first, last: i == destination - 1 ? first : end,
                            firstWeight: left, middleWeight: middleWeight, lastWeight: 256 - left - middle)
            }
        }

        func weight(at position: Int) -> Int {
            if first == last { return 256 }
            if position == first { return firstWeight }
            if position == last { return lastWeight }
            return middleWeight
        }
    }

    private func resized(to size: OutputSize) -> Self {
        var w = min(width, Int(size.width))
        var h = height * w / width
        if h > Int(size.height) {
            h = Int(size.height)
            w = width * h / height
        }
        w = max(1, w)
        h = max(1, h)
        guard w != width || h != height else { return self }
        let columns = Span.axis(source: width, destination: w)
        let rows = Span.axis(source: height, destination: h)
        var result = [UInt8](repeating: 0, count: w * h * 4)
        for (y, row) in rows.enumerated() {
            for (x, column) in columns.enumerated() {
                var sum = SIMD4<Int>.zero
                for sy in row.first...row.last {
                    let wy = row.weight(at: sy)
                    if wy == 0 { continue }
                    for sx in column.first...column.last {
                        let offset = (sy * width + sx) * 4
                        let sample = SIMD4<Int>(Int(rgba[offset]), Int(rgba[offset + 1]),
                                                Int(rgba[offset + 2]), Int(rgba[offset + 3]))
                        sum = sum &+ sample &* (wy * column.weight(at: sx))
                    }
                }
                let dest = (y * w + x) * 4
                for ch in 0..<4 { result[dest + ch] = UInt8(truncatingIfNeeded: sum[ch] >> 16) }
            }
        }
        return Self(rgba: result, width: w, height: h, timestamp: timestamp)
    }

    mutating func applyLevels(automatic: Bool, gamma: Double) {
        var low = 255, high = 0
        if automatic {
            for i in stride(from: 0, to: rgba.count, by: 4) {
                for ch in 0..<3 {
                    let value = Int(rgba[i + ch])
                    low = min(low, value)
                    high = max(high, value)
                }
            }
        }
        let adjustGamma = abs(gamma - 1) > 0.001
        let table = (0..<256).map { i -> UInt8 in
            let value = high > low && i >= low && i <= high ? (i - low) * 255 / (high - low) : i
            return adjustGamma ? UInt8(pow(Double(value) / 255, 1 / gamma) * 255) : UInt8(value)
        }
        for i in stride(from: 0, to: rgba.count, by: 4) {
            for ch in 0..<3 { rgba[i + ch] = table[Int(rgba[i + ch])] }
        }
    }
}
