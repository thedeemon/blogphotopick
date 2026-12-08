import Foundation

struct CropBounds: Equatable, Sendable {
    var left, top, right, bottom: Double

    func within(_ outer: Self) -> Self {
        let width = outer.right - outer.left
        let height = outer.bottom - outer.top
        return Self(left: outer.left + left * width, top: outer.top + top * height,
                    right: outer.left + right * width, bottom: outer.top + bottom * height)
    }
}

struct State: Equatable, Sendable {
    var quarterTurns = 0
    var angle = 0.0
    var crop: CropBounds?
    var autoLevel = false
    var gamma = 1.0

    var levelsChanged: Bool { autoLevel || abs(gamma - 1) > 0.001 }

    // Blogsort's prettySame compares only geometry when reusing the bitmap
    // from immediately before levels and gamma are applied.
    func hasSameGeometry(as other: State) -> Bool {
        guard quarterTurns == other.quarterTurns, abs(angle - other.angle) < 0.001 else { return false }
        switch (crop, other.crop) {
        case (nil, nil): return true
        case let (a?, b?):
            return abs(a.left - b.left) < 0.001 && abs(a.top - b.top) < 0.001
                && abs(a.right - b.right) < 0.001 && abs(a.bottom - b.bottom) < 0.001
        default: return false
        }
    }
}

enum Edit {
    case turn(Int), horizon(Double), crop(CropBounds), autoLevel, gamma(Double), undo, undoAll
}

struct Transformations {
    private var history = [State()]
    var current: State { history[history.count - 1] }

    @discardableResult
    mutating func apply(_ edit: Edit) -> Bool {
        var next = current
        switch edit {
        case .turn(let delta):
            next.crop = nil
            if next.angle == 0 {
                next.quarterTurns += delta
            } else {
                next.angle += Double(delta) * (.pi / 2)
            }
        case .horizon(let angle):
            next.crop = nil
            next.angle += angle
            let turns = next.quarterTurns & 3
            if turns != 0 {
                next.angle += Double(turns) * (.pi / 2)
                next.quarterTurns = 0
            }
        case .crop(let bounds):
            next.crop = next.crop.map { bounds.within($0) } ?? bounds
            next.autoLevel = false
        case .autoLevel:
            guard !next.autoLevel else { return false }
            next.autoLevel = true
        case .gamma(let delta):
            guard next.gamma + delta >= 0.001 else { return false }
            next.gamma += delta
        case .undo:
            guard history.count > 1 else { return false }
            history.removeLast()
            return true
        case .undoAll:
            history = [State()]
            return true
        }
        history.append(next)
        return true
    }
}

struct OutputSize: Codable, Equatable, Sendable {
    var width: Int32 = 1920
    var height: Int32 = 1200
}

struct RenderSettings: Equatable, Sendable {
    var state = State()
    var size = OutputSize()
}
