import Foundation

/// Where torn-off notes come to rest. Pure geometry in screen coordinates (y up),
/// so every rule here can be checked without a window.
enum StickyLayout {
    static let gap: CGFloat = 12
    /// How close an edge has to be before it pulls a dropped note onto it.
    static let reach: CGFloat = 36

    enum Direction { case left, right, up, down }

    /// Lines a dropped note up with the screen's edges and with its neighbours.
    /// Out of reach of everything it stays exactly where it was let go.
    static func snap(_ frame: CGRect, in area: CGRect, others: [CGRect]) -> CGRect {
        var result = clamp(frame, to: area)
        let w = frame.width, h = frame.height
        let near = others.filter { $0.insetBy(dx: -gap - reach, dy: -gap - reach).intersects(result) }
        var xs = [area.minX + gap, area.maxX - gap - w]
        var ys = [area.minY + gap, area.maxY - gap - h]
        for o in near {
            xs += [o.minX, o.maxX - w, o.maxX + gap, o.minX - gap - w]
            ys += [o.maxY - h, o.minY, o.maxY + gap, o.minY - gap - h]
        }
        result.origin.x = nearest(xs, to: result.minX)
        result.origin.y = nearest(ys, to: result.minY)
        result = clamp(result, to: area)

        // Two notes on one spot: slide off to whichever side is closest. A note
        // put squarely over another was meant to go there, so that is left alone.
        guard let hit = others.first(where: { $0.intersects(result) }) else { return result }
        let beside = [CGPoint(x: hit.maxX + gap, y: result.minY), CGPoint(x: hit.minX - gap - w, y: result.minY),
                      CGPoint(x: result.minX, y: hit.maxY + gap), CGPoint(x: result.minX, y: hit.minY - gap - h)]
            .map { CGRect(origin: $0, size: result.size) }
            .filter { r in area.contains(r) && !others.contains { $0.intersects(r) } }
            .min { distance($0, result) < distance($1, result) }
        if let beside, distance(beside, result) <= 120 { return beside }
        return result
    }

    /// The first free place, filling a column down one side and then the next one
    /// in. `insets` keeps clear of a deck docked on that side.
    static func freeSlot(_ size: CGSize, in area: CGRect, others: [CGRect],
                         leftInset: CGFloat = 0, rightInset: CGFloat = 0) -> CGRect {
        var x = area.maxX - gap - rightInset - size.width
        while x >= area.minX + gap + leftInset {
            var y = area.maxY - gap - size.height
            var step = size.width
            while y >= area.minY + gap {
                let r = CGRect(origin: CGPoint(x: x, y: y), size: size)
                guard let hit = others.first(where: { $0.insetBy(dx: -gap + 1, dy: -gap + 1).intersects(r) }) else { return r }
                step = min(step, max(40, r.maxX - hit.minX))
                y = hit.minY - gap - size.height
            }
            x -= step + gap
        }
        // Full: overlap, each one a little further along, like a dealt hand.
        let shift = CGFloat(others.count % 8) * 26
        return clamp(CGRect(x: area.maxX - gap - rightInset - size.width - shift,
                            y: area.maxY - gap - size.height - shift,
                            width: size.width, height: size.height), to: area)
    }

    /// The next resting place in a direction: up against a neighbour, past it, the
    /// middle of the screen, or its edge. Nil when there is nowhere further to go.
    static func step(_ frame: CGRect, _ direction: Direction, in area: CGRect, others: [CGRect]) -> CGRect? {
        let horizontal = direction == .left || direction == .right
        let forward = direction == .right || direction == .up
        let length = horizontal ? frame.width : frame.height
        let here = horizontal ? frame.minX : frame.minY
        let low = horizontal ? area.minX : area.minY, high = horizontal ? area.maxX : area.maxY
        var stops = [low + gap, high - gap - length, (low + high - length) / 2]
        for o in others {
            let a = horizontal ? o.minX : o.minY, b = horizontal ? o.maxX : o.maxY
            stops += [b + gap, a - gap - length]
        }
        return stops
            .filter { forward ? $0 > here + 2 : $0 < here - 2 }
            .filter { $0 >= low + gap - 0.5 && $0 + length <= high - gap + 0.5 }
            .sorted { abs($0 - here) < abs($1 - here) }
            .map { stop -> CGRect in
                var r = frame
                if horizontal { r.origin.x = stop } else { r.origin.y = stop }
                return r
            }
            .first { r in !others.contains { $0.intersects(r) } }
    }

    static func clamp(_ r: CGRect, to area: CGRect) -> CGRect {
        var r = r
        r.size.width = min(r.width, area.width - gap * 2)
        r.size.height = min(r.height, area.height - gap * 2)
        r.origin.x = min(max(r.minX, area.minX + gap), area.maxX - gap - r.width)
        r.origin.y = min(max(r.minY, area.minY + gap), area.maxY - gap - r.height)
        return r
    }

    private static func nearest(_ stops: [CGFloat], to value: CGFloat) -> CGFloat {
        guard let best = stops.min(by: { abs($0 - value) < abs($1 - value) }), abs(best - value) <= reach
        else { return value }
        return best
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.minX - b.minX, a.minY - b.minY) }
}

/// A damped spring for a rectangle. Retargeting it mid-flight keeps its speed, so
/// a note caught while it is still moving never jerks.
struct RectSpring {
    private(set) var value: CGRect
    var target: CGRect
    private var speed: [CGFloat] = [0, 0, 0, 0]
    /// Seconds for one swing, and how quickly it dies away (1 = no overshoot).
    var response: CGFloat = 0.34
    var damping: CGFloat = 0.78

    init(_ value: CGRect, target: CGRect) { self.value = value; self.target = target }

    var isSettled: Bool {
        zip(parts(value), parts(target)).allSatisfy { abs($0 - $1) < 0.4 } && speed.allSatisfy { abs($0) < 6 }
    }

    mutating func advance(_ elapsed: CGFloat) {
        let omega = 2 * .pi / response
        var v = parts(value)
        let t = parts(target)
        // Small fixed steps: a dropped frame must not make it blow up.
        var left = min(elapsed, 0.1)
        while left > 0 {
            let dt = min(left, 1.0 / 240)
            for i in 0..<4 {
                speed[i] += (omega * omega * (t[i] - v[i]) - 2 * damping * omega * speed[i]) * dt
                v[i] += speed[i] * dt
            }
            left -= dt
        }
        value = CGRect(x: v[0], y: v[1], width: max(40, v[2]), height: max(40, v[3]))
    }

    mutating func jump(to rect: CGRect) { value = rect; target = rect; speed = [0, 0, 0, 0] }

    private func parts(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
}
