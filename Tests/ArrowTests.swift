import Foundation

@main struct ArrowTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.000_001 }
    static func same(_ a: CGPoint, _ b: CGPoint) -> Bool { close(a.x, b.x) && close(a.y, b.y) }
    static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    static func main() {
        let cell: CGFloat = 80
        let origin = CGPoint(x: BoardInput.rankLabelWidth, y: BoardInput.boardTopPadding)
        let a1 = BoardArrow.center(of: 0, cell: cell, flipped: false)!
        let h8 = BoardArrow.center(of: 63, cell: cell, flipped: false)!
        check(same(a1, CGPoint(x: origin.x + 40, y: origin.y + 600)), "a1 center includes board labels and top padding")
        check(same(h8, CGPoint(x: origin.x + 600, y: origin.y + 40)), "h8 center is the opposite corner")
        check(same(BoardArrow.center(of: 0, cell: cell, flipped: true)!, h8), "Flipped a1 lands at the normal h8 center")
        for flipped in [false, true] {
            for square in 0..<64 {
                let center = BoardArrow.center(of: square, cell: cell, flipped: flipped)!
                check(BoardInput.square(at: center, origin: origin, cell: cell, flipped: flipped) == square,
                      "Arrow centers agree with pointer hit testing for square \(square), flipped \(flipped)")
            }
        }

        let arrow = BoardArrow(from: 0, to: 7, color: .green)
        let outline = arrow.polygon(cell: cell, flipped: false)
        let end = BoardArrow.center(of: 7, cell: cell, flipped: false)!
        check(outline.count == 7, "Arrow uses a single seven-vertex silhouette")
        check(same(midpoint(outline[0], outline[6]), a1), "Shaft begins at source center")
        check(same(outline[3], end), "Arrow tip ends at destination center")
        check(close(distance(outline[0], outline[6]), cell * 0.24), "Shaft is thick enough for a highlighter")
        check(close(distance(outline[2], outline[4]), cell * 0.65), "Arrowhead is broad")
        check(close(distance(midpoint(outline[2], outline[4]), end), cell * 0.5), "Arrowhead length scales with cells")
        check(close(outline[1].x, outline[2].x) && close(outline[4].x, outline[5].x), "Head and shaft share one neck without overlapping fills")

        for destination in [1, 8, 9] {
            let short = BoardArrow(from: 0, to: destination, color: .red).polygon(cell: cell, flipped: false)
            let target = BoardArrow.center(of: destination, cell: cell, flipped: false)!
            let neck = midpoint(short[1], short[5])
            check(same(short[3], target), "Adjacent-square arrow points to its target")
            check(distance(a1, neck) >= cell * 0.5 - 0.000_001, "Adjacent-square arrows retain a visible shaft")
            check(close(distance(short[0], short[6]), cell * 0.24), "Diagonal and vertical shafts keep the same width")
            check(close(distance(midpoint(short[2], short[4]), target), cell * 0.5), "Short diagonal and vertical arrows retain head proportions")
        }

        for from in [0, 7, 56, 63] {
            for to in [0, 7, 56, 63] where from != to {
                let edgeArrow = BoardArrow(from: from, to: to, color: .green)
                let normal = edgeArrow.polygon(cell: cell, flipped: false)
                let flipped = edgeArrow.polygon(cell: cell, flipped: true)
                for index in normal.indices {
                    let point = normal[index]
                    check(point.x >= origin.x && point.x <= origin.x + cell * 8 &&
                          point.y >= origin.y && point.y <= origin.y + cell * 8,
                          "Corner-to-corner arrow remains inside the board")
                    check(same(flipped[index], CGPoint(x: origin.x * 2 + cell * 8 - point.x,
                                                     y: origin.y * 2 + cell * 8 - point.y)),
                          "Flipping rotates the whole arrow by 180 degrees")
                }
            }
        }

        check(BoardArrow(from: 12, to: 12, color: .green).polygon(cell: cell, flipped: false).isEmpty,
              "A right-click without dragging to another square has no arrow")
        for square in [-1, 64, Int.min, Int.max] {
            check(BoardArrow.center(of: square, cell: cell, flipped: false) == nil, "Invalid squares have no center")
            check(BoardArrow(from: square, to: 0, color: .green).polygon(cell: cell, flipped: false).isEmpty,
                  "Invalid source cannot produce an arrow")
            check(BoardArrow(from: 0, to: square, color: .red).polygon(cell: cell, flipped: true).isEmpty,
                  "Invalid destination cannot produce an arrow")
        }
        for size: CGFloat in [0, -1, .infinity, -.infinity, .nan] {
            check(BoardArrow.center(of: 0, cell: size, flipped: false) == nil, "Invalid cell size has no center")
            check(arrow.polygon(cell: size, flipped: false).isEmpty, "Invalid cell size has no outline")
        }
        check(arrow.id == BoardArrow(from: 0, to: 7, color: .green).id, "Identical arrows keep stable IDs")
        check(arrow.id != BoardArrow(from: 0, to: 7, color: .red).id, "Different arrow colors have distinct IDs")
        check(arrow.id != BoardArrow(from: 7, to: 0, color: .green).id, "Direction is part of arrow identity")
        print("Board arrow tests passed: \(checks) checks")
    }
}
