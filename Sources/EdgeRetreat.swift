import CoreGraphics

// A divider can jump and stop between two callbacks. While the old
// mask still contains the page, measure inward without disturbing
// other windows. A photo across the center must not create a hole.
struct EdgeRetreat {
    let frame: CGRect
    let side: Int
    let scale: CGFloat
    enum Decision { case protect, keep, measure, release }

    static let guardPixels: CGFloat = 192
    private var step = 0
    private var distance: CGFloat = 0
    private var votes = [CGFloat](repeating: 0, count: 4)

    init(frame: CGRect, side: Int, scale: CGFloat) {
        self.frame = frame
        self.side = side
        self.scale = scale
    }

    var measuringInterior: Bool { step < 3 }

    mutating func record(_ share: CGFloat, at index: Int) {
        votes[index] = share
    }

    mutating func next(previousInterior: CGFloat, initialLight: CGFloat, fullScreen: Bool) -> Decision {
        if measuringInterior {
            if step == 0 && votes[2] >= 0.10 { return .keep }
            // A moving divider can change both dimensions. When the
            // sample has stabilized we can instead trim in place.
            let interior = votes[3]
            if fullScreen || interior < 0.03 || previousInterior - interior > 0.03 { return .protect }
            // Both ends dark can mean letterboxing. Avoid fitting
            // the same ambiguous inset on every monitoring cycle.
            if step == 1 && votes[2] < 0.10 { return .keep }
            // A full-width photo can look like a new page boundary.
            // Don't trim a photo-heavy page on this signal alone.
            let startedWithPhoto = initialLight <= 0.70 * frame.width * frame.height
            if step == 0 && (interior <= 0.70 || (startedWithPhoto && interior <= 0.80)) { return .keep }
        }
        if step == 3 {
            // A thin caption can disappear in the average of a large
            // photo. Check the region beyond the perimeter guard in
            // shorter sections before the last one-pixel confirmation.
            guard votes.allSatisfy({ $0 < 0.025 }) else { return .keep }
            step = 4
            return .measure
        }
        if step == 4 { return confirmed ? .release : .keep }
        return narrow() ? .measure : .keep
    }

    private var edge: CGRectEdge { [.minXEdge, .maxXEdge, .minYEdge, .maxYEdge][side] }
    private var length: CGFloat { side < 2 ? frame.width : frame.height }
    var split: (slice: CGRect, remainder: CGRect) { frame.divided(atDistance: distance, from: edge) }

    // Coordinates measured from the old edge toward the page.
    private func band(_ from: CGFloat, _ to: CGFloat) -> CGRect {
        frame.divided(atDistance: from, from: edge).remainder
            .divided(atDistance: to - from, from: edge).slice
    }

    private var range: ClosedRange<CGFloat> {
        let radius = [length, 96 / scale, 10 / scale][step]
        return max(0, distance - radius)...min(length, distance + radius)
    }

    var strips: [CGRect] {
        if step == 3 {
            let depth = (distance * scale - Self.guardPixels) / 4
            return (0..<4).map { i in
                band((CGFloat(i) * depth).rounded() / scale, (CGFloat(i + 1) * depth).rounded() / scale)
            }
        }
        if step == 4 {
            // Check the last dark pixel, first remaining bright pixel,
            // entire released strip and opposite side in one batch.
            return [band(distance - 1 / scale, distance), band(distance, distance + 1 / scale),
                    split.slice, band(length - 1 / scale, length)]
        }
        let r = band(range.lowerBound, range.upperBound)
        let span = side < 2 ? r.height : r.width
        let width = min(12 / scale, span / 8)
        let positions: [CGFloat] = step < 2 ? [0.04, 0.96] : [0.04, 0.5, 0.96]
        var bands = positions.map { fraction in
            let offset = ((span - width) * fraction * scale).rounded() / scale
            return side < 2
                ? CGRect(x: r.minX, y: r.minY + offset, width: r.width, height: width)
                : CGRect(x: r.minX + offset, y: r.minY, width: width, height: r.height)
        }
        if step == 0 {
            // A dark picture can hide a short probe. Check the
            // entire inner edge, and whether the panel still exists.
            bands.append(band(0, 1 / scale))
        } else if step == 1 {
            bands.append(band(length - 1 / scale, length))
        }
        // Continue watching the whole panel while refining. A fast
        // drag can leave a narrow probe before the next callback.
        bands.append(frame)
        return bands
    }

    private mutating func narrow() -> Bool {
        // Prefer the least obstructed cross section. The native
        // boundary test below rejects an estimate inside the paper.
        let brightest = votes.prefix(step < 2 ? 2 : 3).max() ?? 0
        guard brightest > 0, brightest < 1 || step == 0 else { return false }
        let interval = range
        let depth = interval.upperBound - (interval.upperBound - interval.lowerBound) * brightest
        distance = max(1, (depth * scale).rounded()) / scale
        // A remnant smaller than a corner probe may be a toolbar
        // rather than the original document.
        guard length - distance >= 32 / scale else { return false }
        step += 1
        // Each section must contain at least one physical pixel.
        if step == 3 && distance * scale < Self.guardPixels + 4 { step = 4 }
        return true
    }

    private var confirmed: Bool {
        // A narrow caption inside the perimeter may not be bright
        // enough to trigger its guard. Keep the whole-strip check
        // independent of the additional samples farther away.
        return votes[0] < 0.02 && votes[1] > 0.65 && votes[2] < 0.01 && votes[3] > 0.50
    }
}
