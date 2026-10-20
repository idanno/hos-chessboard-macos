import Foundation

/// Maps a pointer in the board's coordinate space to a native a1-based square.
enum BoardInput {
    /// Shared with ChessBoardView so pointer hit testing cannot drift from the
    /// rendered layout.
    static let rankLabelWidth: CGFloat = 22
    static let boardTopPadding: CGFloat = 7

    /// - Parameter origin: The top-left corner of the a8 square's cell in the
    ///   same coordinate space as `point`.
    static func square(at point: CGPoint, origin: CGPoint, cell: CGFloat, flipped: Bool) -> Int? {
        guard cell > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let x = point.x - origin.x, y = point.y - origin.y
        guard x >= 0, y >= 0, x < cell * 8, y < cell * 8 else { return nil }
        let column = Int(x / cell), row = Int(y / cell)
        return (flipped ? row : 7 - row) * 8 + (flipped ? 7 - column : column)
    }
}
