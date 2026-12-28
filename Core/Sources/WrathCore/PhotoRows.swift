import Foundation

/// Arranges photos of different shapes in rows of equal width, keeping their order and without cropping them.
public enum PhotoRows {
    /// The height rows aim for, in points: taller on a wide screen, which would otherwise show many small photos.
    static func height(in width: Double) -> Double { min(340, max(230, width * 0.32)) }
    /// The tallest a large first photo may be.
    static let tallestFirst = 640.0
    /// Panoramas and long screenshots are laid out, and so cropped, as if they were at most this wide or tall.
    static let ratios = 0.5...3.0

    /// The photo's width divided by its height, within reason. Unreadable photos count as square.
    public static func ratio(width: Double, height: Double) -> Double {
        guard width > 0, height > 0 else { return 1 }
        return min(ratios.upperBound, max(ratios.lowerBound, width / height))
    }

    /// The photos in each row, given every photo's `ratio`. The first photo gets a row of its own if the others
    /// then still fill theirs.
    public static func arrange(_ ratios: [Double], width: Double) -> [Range<Int>] {
        guard let first = ratios.first, width > 0 else { return [] }
        let even = rows(ratios, from: 0, width: width)
        guard width / first <= tallestFirst else { return joiningShortEnd(even, ratios, width) }
        let large = [0..<1] + rows(ratios, from: 1, width: width)
        if isFull(large.last, ratios, width) || ratios.count == 1 { return large }
        return joiningShortEnd(even, ratios, width)
    }

    private static func rows(_ ratios: [Double], from start: Int, width: Double) -> [Range<Int>] {
        let height = height(in: width)
        var rows: [Range<Int>] = []
        var start = start
        while start < ratios.count {
            var end = start + 1
            var total = ratios[start]
            // Take another photo while that brings the row closer to the height it should have.
            while end < ratios.count, abs(width / (total + ratios[end]) - height) < abs(width / total - height) {
                total += ratios[end]
                end += 1
            }
            rows.append(start..<end)
            start = end
        }
        return rows
    }

    /// A last row with too few photos would tower over the others, so its photos join the row before.
    private static func joiningShortEnd(_ rows: [Range<Int>], _ ratios: [Double], _ width: Double) -> [Range<Int>] {
        guard rows.count > 1, let last = rows.last, !isFull(last, ratios, width) else { return rows }
        return rows.dropLast(2) + [rows[rows.count - 2].lowerBound..<last.upperBound]
    }

    private static func isFull(_ row: Range<Int>?, _ ratios: [Double], _ width: Double) -> Bool {
        guard let row else { return false }
        return width / ratios[row].reduce(0, +) <= height(in: width) * 1.5
    }
}
