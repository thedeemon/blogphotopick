import Adwaita
import Foundation

// Store image-relative points so that the marks follow the photo when it resizes.
struct MarkPair {
    private(set) var points: [CGPoint] = []

    mutating func place(_ point: CGPoint, in frame: CGRect) {
        let relative = CGPoint(x: (point.x - frame.minX) / frame.width,
                               y: (point.y - frame.minY) / frame.height)
        guard points.count == 2 else {
            if points.first != relative { points.append(relative) }
            return
        }
        func distance(_ p: CGPoint) -> Double {
            hypot((p.x - relative.x) * frame.width, (p.y - relative.y) * frame.height)
        }
        let nearest = distance(points[1]) < distance(points[0]) ? 1 : 0
        points[nearest] = relative
    }

    func positions(in frame: CGRect) -> [CGPoint] {
        points.map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
    }
}

@MainActor
final class PreviewMarks {
    enum Mode { case crop, horizon }

    let area = DrawingArea()
    private let preview: Picture
    private var crop = MarkPair()
    private var horizon = MarkPair()
    private var active: Mode?

    init(preview: Picture) {
        self.preview = preview
        addGesture(button: 1, mode: .crop)
        addGesture(button: 3, mode: .horizon)
        area.setDrawFunc { [weak self] cr, _, _ in self?.draw(cr) }
    }

    var cropSelection: CropBounds? {
        let p = crop.points
        guard p.count == 2, p[0].x != p[1].x, p[0].y != p[1].y else { return nil }
        return CropBounds(left: min(p[0].x, p[1].x), top: min(p[0].y, p[1].y),
                          right: max(p[0].x, p[1].x), bottom: max(p[0].y, p[1].y))
    }

    var horizonAngle: Double? {
        guard let frame else { return nil }
        let p = horizon.positions(in: frame).sorted { $0.x < $1.x }
        guard p.count == 2, p[0].x != p[1].x, p[0].y != p[1].y else { return nil }
        return atan2(p[1].y - p[0].y, p[1].x - p[0].x)
    }

    func imageChanged() {
        active = nil
        area.queueDraw()
    }

    func clear() {
        crop = MarkPair()
        horizon = MarkPair()
        imageChanged()
    }

    private var frame: CGRect? {
        guard let size = preview.intrinsicSize, area.width > 0, area.height > 0 else { return nil }
        let scale = min(1, Double(area.width) / Double(size.width), Double(area.height) / Double(size.height))
        let w = Double(size.width) * scale, h = Double(size.height) * scale
        return CGRect(x: (Double(area.width) - w) / 2, y: (Double(area.height) - h) / 2, width: w, height: h)
    }

    private func addGesture(button: UInt32, mode: Mode) {
        let drag = GestureDrag()
        gtk_gesture_single_set_button(drag.opaquePointer, button)
        var origin = CGPoint.zero
        drag.onDragBegin { [weak self] x, y in
            origin = CGPoint(x: x, y: y)
            self?.active = mode
            self?.place(origin, mode: mode)
        }
        drag.onDragUpdate { [weak self] dx, dy in
            self?.place(CGPoint(x: origin.x + dx, y: origin.y + dy), mode: mode)
        }
        drag.onDragEnd { [weak self] _, _ in self?.active = nil }
        area.addController(drag)
    }

    private func place(_ point: CGPoint, mode: Mode) {
        guard active == mode else { return }
        guard let frame, frame.contains(point) else {
            active = nil
            return
        }
        switch mode {
        case .crop: crop.place(point, in: frame)
        case .horizon: horizon.place(point, in: frame)
        }
        area.queueDraw()
    }

    private func draw(_ cr: CairoContext) {
        guard let frame else { return }
        cr.rectangle(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        cairo_clip(cr.pointer)
        cr.setLineWidth(1)
        func cross(_ point: CGPoint) {
            cr.moveTo(x: point.x - 10, y: point.y)
            cr.lineTo(x: point.x + 10, y: point.y)
            cr.moveTo(x: point.x, y: point.y - 10)
            cr.lineTo(x: point.x, y: point.y + 10)
        }
        cr.setSourceRGB(1, 0, 0)
        for point in horizon.positions(in: frame) { cross(point) }
        cr.stroke()
        cr.setSourceRGB(1, 1, 0)
        let corners = crop.positions(in: frame)
        if corners.count == 2 {
            let a = corners[0], b = corners[1]
            cr.rectangle(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        } else if let point = corners.first {
            cross(point)
        }
        cr.stroke()
    }
}
