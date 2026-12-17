import AppKit
import QuartzCore

/// A coarse scan decides where to place solid masks. Never cut a hole
/// in the mask because of the color of text, photos or faces inside.
@MainActor
final class RectFocus: NSObject, CALayerDelegate {
    private static let columns = 6
    private static let rows = 3
    private static let horizontalMargin: CGFloat = 29
    private static let verticalMargin: CGFloat = 22
    private var sensors = [CALayer]()
    private let makeSensors: (Int) -> [CALayer]
    private let makeSafety: (CGFloat) -> CALayer?
    private let safety = CALayer()
    private let bounds: CGRect
    private let envelope = CALayer()
    private let fill = CAShapeLayer()
    private let cover = CALayer()
    private weak var backdrop: CALayer?
    private var tiles = [CGFloat](repeating: 0, count: columns * rows)
    private var startIndex = 0
    private var pending = Set<Int>()
    private var frames = [CGRect]()
    private var watchRow = -1
    private var edges = [CGFloat](repeating: 0, count: 4)
    private var frameIndex = 0
    private var separators = [CGFloat](repeating: 0, count: 2)
    private var watching: Bool { startIndex == tiles.count && frameIndex == frames.count }

    init(bounds: CGRect, makeSensors: @escaping (Int) -> [CALayer], makeSafety: @escaping (CGFloat) -> CALayer?) {
        self.makeSafety = makeSafety
        self.bounds = bounds
        self.makeSensors = makeSensors
        super.init()
        envelope.frame = bounds
        fill.frame = bounds
        fill.fillColor = NSColor.black.cgColor
        cover.frame = bounds
        cover.backgroundColor = NSColor.black.cgColor
        safety.frame = bounds
        envelope.addSublayer(safety)
        envelope.addSublayer(fill)
        envelope.addSublayer(cover)
    }

    func start(on backdrop: CALayer) {
        backdrop.mask = nil
        cover.removeAllAnimations()
        self.backdrop = backdrop
        startIndex = 0
        frames.removeAll()
        frameIndex = 0
        watchRow = -1
        safety.sublayers = nil
        fill.path = nil
        cover.opacity = 1
        nextBatch()
    }

    func stop() {
        guard let backdrop else { return }
        self.backdrop = nil
        pending.removeAll()
        for sensor in sensors { sensor.removeFromSuperlayer() }
        backdrop.mask = nil
        cover.removeAllAnimations()
    }

    // Four probes are reliable on both displays. Two columns per
    // participant in a 3x3 gallery also pick up narrow portrait pages.
    private func nextBatch() {
        let w = bounds.width / CGFloat(Self.columns)
        let h = bounds.height / CGFloat(Self.rows)
        guard let backdrop, let root = backdrop.superlayer else { return }
        for sensor in sensors { sensor.removeFromSuperlayer() }
        // New probes keep delayed callbacks from a previous position
        // out of the next batch, including when switching monitoring rows.
        sensors = makeSensors(watchRow >= 0 ? 3 : 4)

        pending = Set(sensors.indices)
        for (i, sensor) in sensors.enumerated() {
            if frameIndex < frames.count {
                // A cell can miss a thin strip of the document. Measure
                // only the outer edges, away from neighboring corners.
                let box = frames[frameIndex]
                let r = min(218, min(box.width, box.height) * 0.45)
                let axis = [box.minX, box.maxX, box.minY, box.maxY][i]
                let strip: CGRect
                if i < 2 {
                    strip = CGRect(x: axis - r, y: box.minY + box.height * 0.28,
                                   width: r * 2, height: box.height * 0.44)
                } else {
                    // A narrow page and a short gallery panel can have
                    // the same votes. Check all the way to the row edge
                    // if the usual overhang would leave a gap.
                    let end = (i == 2 ? floor(axis / h) : ceil(axis / h)) * h
                    let margin = abs(end - axis)
                    let outward = margin > Self.verticalMargin
                    // Across the margin, a centered avatar below a
                    // slide should not look like the slide continues.
                    let width = box.width * (outward ? 1 : 0.40)
                    strip = CGRect(x: box.midX - width / 2, y: outward ? min(axis, end) : axis - r,
                                   width: width, height: outward ? margin : r * 2)
                }
                sensor.frame = strip.intersection(bounds).integral
            } else if watching {
                sensor.frame = watchRegion(i).0
            } else {
                let index = startIndex + i
                if index < tiles.count {
                    sensor.frame = CGRect(x: CGFloat(index % Self.columns) * w, y: CGFloat(index / Self.columns) * h,
                                          width: w, height: h)
                } else {
                    // The final pair samples the inner gutters of a
                    // gallery. A continuous sheet crosses those gutters.
                    let x = CGFloat(index - tiles.count + 1) * 2 * w
                    sensor.frame = CGRect(x: x - w / 24, y: 0, width: w / 12, height: bounds.height)
                }
            }
            sensor.delegate = self
            root.insertSublayer(sensor, below: backdrop)
        }
    }

    private static func rectangles(_ tiles: [CGFloat], in bounds: CGRect, separators: [CGFloat]) -> [CGRect] {
        let w = bounds.width / CGFloat(columns)
        let h = bounds.height / CGFloat(rows)
        // Group consecutive columns first. A bounding rectangle around
        // a whole L-shaped group would dim the participant in the gap.
        let minimumShare: CGFloat = 0.23
        var spans = [(lo: Int, hi: Int, bottom: Int, top: Int)]()
        for row in 0..<rows {
            var col = 0
            while col < columns {
                // Ignore isolated light text and controls within a cell.
                guard tiles[row * columns + col] >= minimumShare else { col += 1; continue }
                let lo = col
                while col < columns && tiles[row * columns + col] >= minimumShare { col += 1 }
                // Only a seam inside this span can indicate a single
                // sheet. A bright neighbor must not bridge two panels.
                let bridgePhoto = separators.indices.contains { i in
                    let column = (i + 1) * 2
                    return lo < column && column < col && separators[i] > 0.15
                }
                if let i = spans.lastIndex(where: {
                    $0.lo == lo && $0.hi == col && ($0.top == row || bridgePhoto)
                }) {
                    spans[i].top = row + 1
                } else {
                    spans.append((lo, col, row, row + 1))
                }
            }
        }
        // Even a single bright cell may be a second, smaller window.
        let columnCount = columns
        return spans.map { span in
            // Normalize by the fullest cross section. If the page only
            // occupies half a row it may still fill the entire column.
            func extent(_ lo: Int, _ hi: Int, _ pitch: CGFloat, normalize: Bool, _ sample: (Int) -> CGFloat) -> (CGFloat, CGFloat) {
                let peak = normalize ? (lo..<hi).map(sample).max()! : 1
                let start = CGFloat(lo + 1) - sample(lo) / peak
                let end = CGFloat(hi - 1) + sample(hi - 1) / peak
                return (start * pitch, end * pitch)
            }
            func columnShare(_ col: Int) -> CGFloat {
                (span.bottom..<span.top).map { tiles[$0 * columnCount + col] }.max()!
            }
            // At a corner only part of a row AND column may be white.
            // Retain a partial neighboring column when the strongest
            // row indicates a continuation beyond the detected span.
            // Skip a faint continuation only if the overhang already
            // covers its width. The tile threshold would lose thin rims.
            let peak = (span.lo..<span.hi).map(columnShare).max()!
            let coveredShare = peak * horizontalMargin / w
            func continues(_ col: Int, from edge: Int) -> Bool {
                // A partial edge means the sheet already ends inside
                // that column. Don't jump the gap to an adjacent avatar.
                guard (0..<columnCount).contains(col),
                      columnShare(edge) >= peak - coveredShare else { return false }
                let share = columnShare(col)
                return share < minimumShare && share >= coveredShare
            }
            let lo = continues(span.lo - 1, from: span.lo) ? span.lo - 1 : span.lo
            let hi = continues(span.hi, from: span.hi - 1) ? span.hi + 1 : span.hi
            let (x, right) = extent(lo, hi, w, normalize: true, columnShare)
            // A wide panel can straddle two rows without filling
            // either. Scaling it up to a full row covers the faces below.
            // A third row provides a middle sample for tall pages.
            let straddles = span.top - span.bottom == 2 && span.hi - span.lo > 1
            let (y, top) = extent(span.bottom, span.top, h, normalize: !straddles) { row in
                (span.lo..<span.hi).map { tiles[row * columns + $0] }.max()!
            }
            return CGRect(x: x, y: y, width: right - x, height: top - y).integral.intersection(bounds)
        }
    }

    // Check overlapping corners before the fade, then watch one
    // row per batch to detect moves with equal corner totals.
    private func watchRegion(_ i: Int) -> (CGRect, CGFloat) {
        watchRow < 0 ? region(i % 2 * 2, i / 2, 4, 2) : region(i * 2, watchRow, 2, 1)
    }

    // Overlap the safety zones. A page jumping into the next column
    // may leave the middle column's total brightness unchanged.
    private func region(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> (CGRect, CGFloat) {
        var sum: CGFloat = 0
        for row in y..<(y + height) {
            for col in x..<(x + width) { sum += tiles[row * Self.columns + col] }
        }
        let w = bounds.width / CGFloat(Self.columns), h = bounds.height / CGFloat(Self.rows)
        let rect = CGRect(x: CGFloat(x) * w, y: CGFloat(y) * h,
                          width: CGFloat(width) * w, height: CGFloat(height) * h)
        return (rect, sum / CGFloat(width * height))
    }

    // Leave a little less headroom here than the six percentage
    // points used for rescanning. Cover a jump before rebuilding.
    private func addSafetyZones() {
        for y in 0..<Self.rows {
            for x in [0, 2, 3] {
                let (rect, baseline) = region(x, y, x == 2 ? 2 : 3, 1)
                if baseline < 0.94, let zone = makeSafety(baseline + 0.055) {
                    zone.frame = rect
                    safety.addSublayer(zone)
                }
            }
        }
    }

    private func refine(_ index: Int) {
        // A modest overhang is preferable to an exposed white rim.
        // Never shrink an edge into a dark image inside the page.
        let old = frames[index]
        // Limit inward drift to about a fifth of a 4K column even
        // when a dark image occupies most of an edge sample.
        let limit = min(132, min(old.width, old.height) / 4)
        // A photo can cross a sheet of any height. A narrow reading
        // through the middle must not erase the widest measured row.
        let left = min(old.minX, edges[0])
        let right = max(old.maxX, edges[1])
        let bottom = min(old.minY + limit, edges[2])
        let top = max(old.maxY - limit, edges[3])
        let adjusted = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        // Horizontal estimates need more margin because columns are
        // frequently only partly covered. Round before clipping so a
        // full-screen page stays protected all the way into the corners.
        frames[index] = adjusted.insetBy(dx: -Self.horizontalMargin, dy: -Self.verticalMargin).integral
    }

    private func reveal(on backdrop: CALayer) {
        guard !frames.isEmpty else { return }
        let path = CGMutablePath()
        for frame in frames {
            path.addRoundedRect(in: frame, cornerWidth: 14, cornerHeight: 14)
        }
        addSafetyZones()
        fill.path = path
        backdrop.mask = envelope
        cover.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        // Soften the return to normal without extending the scan's
        // visible delay by another half second.
        fade.duration = 0.30
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cover.add(fade, forKey: "settle")
    }

    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard value.isFinite, let backdrop, let i = sensors.firstIndex(of: layer) else { return }
        let share = min(1, max(0, value / Double(AreaThreshold.vote)))
        if watching {
            // Compare to the scan, not just the previous callback. Also
            // reject a layout that moved while it was being measured.
            let (_, expected) = watchRegion(i)
            guard pending.remove(i) != nil else { return }
            if abs(share - expected) <= 0.06 {
                guard pending.isEmpty else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if watchRow < 0 { reveal(on: backdrop) }
                watchRow = (watchRow + 1) % Self.rows
                nextBatch()
                CATransaction.commit()
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            start(on: backdrop)
            CATransaction.commit()
            return
        }
        guard pending.remove(i) != nil else { return }
        if startIndex < tiles.count {
            if startIndex + i < tiles.count { tiles[startIndex + i] = share }
            else { separators[startIndex + i - tiles.count] = share }
        } else {
            // Leave room for ink crossing an otherwise bright edge.
            // When a dark image crosses the entire probe its reading
            // gives no edge. Keep the coarse boundary in that case.
            let r = layer.frame
            let box = frames[frameIndex]
            // White in the outer margin can sit beyond a photo.
            // Protect the whole margin when the signal is strong
            // enough to distinguish paper from sparse controls.
            let outward = (i == 2 && r.maxY <= box.minY) || (i == 3 && r.minY >= box.maxY)
            let paper: CGFloat
            if outward {
                paper = share >= 0.20 ? 1 : share
            } else {
                paper = share < 0.20 ? 0.5 : min(1, share / 0.92)
            }
            switch i {
            case 0: edges[i] = r.maxX - r.width * paper
            case 1: edges[i] = r.minX + r.width * paper
            case 2: edges[i] = r.maxY - r.height * paper
            default: edges[i] = r.minY + r.height * paper
            }
        }
        guard pending.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if startIndex < tiles.count {
            startIndex = min(tiles.count, startIndex + sensors.count)
            if startIndex == tiles.count {
                frames = Self.rectangles(tiles, in: bounds, separators: separators)
            }
        } else {
            refine(frameIndex)
            frameIndex += 1
        }
        nextBatch()
    }
}
