import Foundation

enum BoardArrowColor: String, Equatable {
    case green, red
}

/// A temporary board annotation, stored in native a1-based square coordinates.
struct BoardArrow: Equatable, Identifiable {
    let from: Int
    let to: Int
    let color: BoardArrowColor

    var id: String { "\(from)-\(to)-\(color.rawValue)" }

    /// Uses the same top-left coordinate space as board pointer hit testing.
    static func center(of square: Int, cell: CGFloat, flipped: Bool) -> CGPoint? {
        guard (0..<64).contains(square), cell.isFinite, cell > 0 else { return nil }
        let file = square % 8, rank = square / 8
        let column = flipped ? 7 - file : file
        let row = flipped ? rank : 7 - rank
        let point = CGPoint(
            x: BoardInput.rankLabelWidth + (CGFloat(column) + 0.5) * cell,
            y: BoardInput.boardTopPadding + (CGFloat(row) + 0.5) * cell
        )
        return point.x.isFinite && point.y.isFinite ? point : nil
    }

    /// A single filled outline avoids darker seams where a translucent shaft
    /// and arrowhead would overlap. The tip ends at the destination's center.
    func polygon(cell: CGFloat, flipped: Bool) -> [CGPoint] {
        guard from != to,
              let start = Self.center(of: from, cell: cell, flipped: flipped),
              let end = Self.center(of: to, cell: cell, flipped: flipped) else { return [] }
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 0 else { return [] }
        let ux = dx / length, uy = dy / length
        let px = -uy, py = ux
        let shaftHalfWidth = cell * 0.12
        let headHalfWidth = cell * 0.325
        let headLength = min(cell * 0.5, length * 0.5)
        let neck = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)

        func offset(_ point: CGPoint, _ amount: CGFloat) -> CGPoint {
            CGPoint(x: point.x + px * amount, y: point.y + py * amount)
        }
        return [
            offset(start, shaftHalfWidth),
            offset(neck, shaftHalfWidth),
            offset(neck, headHalfWidth),
            end,
            offset(neck, -headHalfWidth),
            offset(neck, -shaftHalfWidth),
            offset(start, -shaftHalfWidth)
        ]
    }
}
