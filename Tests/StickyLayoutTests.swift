import Foundation

enum StickyLayoutTests {
    static func run(check: (Bool, String) -> Void) {
        let area = CGRect(x: -1680, y: 0, width: 1680, height: 945)
        let size = CGSize(width: 300, height: 260)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: size) }

        check(StickyLayout.snap(at(-900, 400), in: area, others: []) == at(-900, 400), "free drop stays put")
        check(StickyLayout.snap(at(-330, 660), in: area, others: []) == at(-312, 673), "corner pulls it in")
        let a = at(-900, 400)
        check(StickyLayout.snap(at(-575, 415), in: area, others: [a]) == at(-588, 400), "lines up beside a neighbour")
        let off = StickyLayout.snap(at(-620, 400), in: area, others: [a])
        check(!off.intersects(a), "a slight overlap slides clear: \(off)")
        check(StickyLayout.snap(at(-890, 480), in: area, others: [a]).intersects(a), "put on top on purpose stays on top")

        var placed: [CGRect] = []
        for _ in 0..<12 { placed.append(StickyLayout.freeSlot(size, in: area, others: placed)) }
        check(placed[0] == at(-312, 673) && placed[1] == at(-312, 401), "slots fill down the right side")
        for (i, r) in placed.enumerated() {
            check(area.contains(r), "slot \(i) is on screen")
            check(!placed[..<i].contains { $0.intersects(r) }, "slot \(i) is free")
        }
        for _ in 0..<20 { placed.append(StickyLayout.freeSlot(size, in: area, others: placed)) }
        check(placed.allSatisfy(area.contains), "a full screen still places notes on screen")

        let start = at(-312, 673)
        check(StickyLayout.step(start, .right, in: area, others: []) == nil, "nowhere further right")
        check(StickyLayout.step(start, .left, in: area, others: []) == at(-990, 673), "left stops in the middle")
        check(StickyLayout.step(at(-990, 673), .left, in: area, others: []) == at(-1668, 673), "then at the edge")
        let below = StickyLayout.step(start, .down, in: area, others: [at(-312, 401)])
        check(below.map { $0.minY < 401 && !$0.intersects(at(-312, 401)) } == true, "steps past a neighbour")

        var spring = RectSpring(at(0, 0), target: at(500, 300))
        var t = 0.0
        while !spring.isSettled, t < 3 { spring.advance(1.0 / 60); t += 1.0 / 60 }
        check(t < 0.9, "spring comes to rest promptly: \(t)")
        spring.jump(to: at(0, 0)); spring.target = at(500, 300); spring.advance(5)
        check(spring.value.minX.isFinite && spring.value.minX < 700, "a long stall does not throw it off")
    }
}
