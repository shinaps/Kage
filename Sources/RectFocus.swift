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
    private let makeSensors: (Int, Double) -> [CALayer]
    enum Protection {
        case change(CGFloat)
        case perimeter(Float)
        case corner
    }
    private let makeSafety: (Protection) -> CALayer?
    private let safety = CALayer()
    private let bounds: CGRect
    private let envelope = CALayer()
    private let fill = CAShapeLayer()
    private let cover = CALayer()
    private weak var backdrop: CALayer?
    private var tiles = [CGFloat](repeating: 0, count: columns * rows)
    private struct Outside {
        let rect: CGRect
        var share: CGFloat = 0
    }
    private var outside = [Outside]()
    private var measured = 0
    private var retry: Task<Void, Never>?
    private var attempted = false
    private var initialVotes: [CGFloat]?
    private var watchCount: Int { outside.isEmpty ? 0 : 1 }
    private var lastInterior: CGFloat = 0
    private var missingIndex: Int?
    private var startIndex = 0
    private var pending = Set<Int>()
    private var frames = [CGRect]()
    private var watchRow = -1
    private var edges = [CGFloat](repeating: 0, count: 4)
    private let scale: CGFloat
    private var pass = 0
    private enum Layout {
        case document, uniformGrid, staggeredGrid
    }
    private var layout = Layout.document
    private var panelGrid: Bool { layout != .document }
    private enum ExteriorPass { case rim, firstEnd, oppositeEnd, middle }
    private enum CompactFit {
        case project(CGPoint, retry: Bool)
        case fallback
        case refining
        case checking([CGRect], ExteriorPass)
    }
    private var compact: CompactFit?
    private var oppositeEnds = [CGRect]()
    private var gridTemplate: CGRect?
    private var previous: CGRect?
    private var testingTemplate = false
    private struct EdgeCheck {
        let rect: CGRect
        let share: CGFloat
        let frame: Int
        let side: Int
    }
    private var pendingChecks = [EdgeCheck]()
    private var retreat: EdgeRetreat?
    private let released = CAShapeLayer()
    private var unresolved = false
    private var cornerShares = [CGFloat]()
    private var samplingCorners: Bool { watching && cornerShares.count < 4 && !unresolved && frames.count == 1 }
    private var estimates = [CGFloat](repeating: 0, count: 4)
    private var checks = [EdgeCheck]()
    private var checkIndex = 0
    private var frameIndex = 0
    private var separators = [CGFloat](repeating: 0, count: 2)
    private var watching: Bool { startIndex == tiles.count && frameIndex == frames.count }

    init(bounds: CGRect, scale: CGFloat, makeSensors: @escaping (Int, Double) -> [CALayer],
         makeSafety: @escaping (Protection) -> CALayer?) {
        self.scale = scale
        self.makeSafety = makeSafety
        self.bounds = bounds
        self.makeSensors = makeSensors
        super.init()
        envelope.frame = bounds
        fill.contentsScale = scale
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
        retry?.cancel()
        retry = nil
        attempted = false
        initialVotes = nil
        backdrop.mask = nil
        cover.removeAllAnimations()
        released.removeAllAnimations()
        released.removeFromSuperlayer()
        retreat = nil
        self.backdrop = backdrop
        startIndex = 0
        outside.removeAll()
        measured = 0
        missingIndex = nil
        frames.removeAll()
        checks.removeAll()
        cornerShares.removeAll()
        checkIndex = 0
        pass = 0
        layout = .document
        compact = nil
        oppositeEnds.removeAll()
        gridTemplate = nil
        previous = nil
        unresolved = false
        frameIndex = 0
        watchRow = -1
        safety.sublayers = nil
        fill.removeAllAnimations()
        fill.path = nil
        cover.opacity = 1
        nextBatch()
    }

    // A transient obstruction deserves an immediate second pass.
    // Persistent uncertainty keeps full protection with much less
    // sensor churn. A new session cancels the old retry.
    private func rescan(_ backdrop: CALayer) {
        // A new window cannot become normal background simply by
        // surviving a retry. Keep the pre-change votes until the new
        // layout accounts for it or the display leaves this session.
        let original = initialVotes
        if !attempted {
            start(on: backdrop)
            initialVotes = original
            attempted = true
            return
        }
        for sensor in sensors { sensor.removeFromSuperlayer() }
        sensors.removeAll()
        retry = Task { @MainActor [weak self, weak backdrop] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let backdrop, self.backdrop === backdrop else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.start(on: backdrop)
            self.initialVotes = original
            self.attempted = true
            CATransaction.commit()
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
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
        let retreatStrips = retreat?.strips
        if let retreat {
            sensors = retreat.measuringInterior ? makeSensors(3, 1) + makeSensors(1, 0.0625) : makeSensors(4, 1)
        } else {
            let count = watchRow >= 0 ? watchCount + 1 : 4
            // The short cross sections need native samples to separate
            // narrow white margins from ink. Keep monitoring inexpensive.
            if case let .checking(strips, _) = compact {
                sensors = makeSensors(strips.count, 1)
            } else {
                let native = samplingCorners || compact != nil
                sensors = makeSensors(count, native ? 1 : [0.0625, 0.125, 0.5, 1][pass])
            }
            if watchRow >= 0 { sensors += makeSensors(2, 1) }
        }
        pending = Set(sensors.indices)
        for (i, sensor) in sensors.enumerated() {
            if let retreatStrips {
                sensor.frame = retreatStrips[i]
            } else if case let .checking(strips, _) = compact {
                sensor.frame = strips[i]
            } else if samplingCorners {
                let r = frames[0]
                let size = min(32 / scale, min(r.width, r.height) / 2)
                sensor.frame = CGRect(x: i.isMultiple(of: 2) ? r.minX : r.maxX - size,
                                      y: i < 2 ? r.minY : r.maxY - size, width: size, height: size)
            } else if pass > 0 {
                sensor.frame = fineStrip(i)
            } else if case let .project(center, _) = compact {
                // Measure from inside the paper, so a strip cannot miss
                // both edges of a page narrower than a single scan cell.
                let dx = 1.5 * w, dy = 1.5 * h
                let strip = i < 2
                    ? CGRect(x: i == 0 ? center.x - dx : center.x, y: center.y - h / 16,
                             width: dx, height: h / 8)
                    : CGRect(x: center.x - w / 16, y: i == 2 ? center.y - dy : center.y,
                             width: w / 8, height: dy)
                sensor.frame = strip.intersection(bounds).integral
            } else if frameIndex < frames.count {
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

    private func rectangles(allowGrid: Bool) -> [CGRect] {
        let tiles = self.tiles
        let columns = Self.columns, rows = Self.rows
        let horizontalMargin = Self.horizontalMargin
        let w = bounds.width / CGFloat(columns)
        let h = bounds.height / CGFloat(rows)
        // Split adjacent bright cells only where the thin gutter
        // samples confirm separate panels. Keep continuous paper whole.
        let bright = (0..<9).filter { tiles[$0 * 2] > 0.55 && tiles[$0 * 2 + 1] > 0.55 }
        if allowGrid && bright.count >= 2 && separators.allSatisfy({ $0 < 0.08 }) &&
            bright.count * 2 == tiles.filter({ $0 > 0.22 }).count {
            layout = .uniformGrid
            return bright.map { CGRect(x: CGFloat($0 % 3) * 2 * w, y: CGFloat($0 / 3) * h,
                                       width: 2 * w, height: h) }
        }
        // In two rows of staggered panels the middle band can include
        // both rows. Joining its votes would shade the faces in between.
        // Only use this hypothesis when all three bands contain light,
        // the outer panels alternate, and no cell is close to full.
        if allowGrid && (tiles.max() ?? 0) < 0.68 && tiles[columns..<(2 * columns)].contains(where: { $0 > 0.25 }) {
            func panels(_ row: Int) -> Set<Int> {
                Set((0..<3).filter { x in
                    let cell = row * columns + 2 * x
                    return min(tiles[cell], tiles[cell + 1]) > 0.22
                })
            }
            let lower = panels(0), upper = panels(2)
            let explained = (0..<columns).allSatisfy { col in
                tiles[columns + col] < 0.23 || lower.contains(col / 2) || upper.contains(col / 2)
            }
            if explained && !lower.isEmpty && !upper.isEmpty && lower.isDisjoint(with: upper) {
                layout = .staggeredGrid
                var result = [CGRect]()
                for (row, cells) in [lower, upper].enumerated() {
                    for col in cells.sorted() {
                        result.append(CGRect(x: CGFloat(col) * 2 * w, y: row == 0 ? h / 2 : 1.5 * h,
                                             width: 2 * w, height: h))
                    }
                }
                return result
            }
        }
        // Group consecutive columns first. A bounding rectangle around
        // a whole L-shaped group would dim the participant in the gap.
        // A sheet just above 5% centered on a grid crossing can
        // split into four shares of 22.5%. Lower the seed threshold
        // only if the normal scan would not yield any candidates.
        let minimumShare: CGFloat = tiles.contains { $0 >= 0.23 } ? 0.23 : 0.20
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
                // A corner cell may miss the threshold only because
                // the row contains a short strip of the same page.
                // Match the normalized horizontal profiles before
                // joining spans of different widths.
                if let i = spans.lastIndex(where: { span in
                    if span.lo == lo && span.hi == col { return span.top == row || bridgePhoto }
                    guard span.top == row, span.lo < col && span.hi > lo else { return false }
                    let range = min(span.lo, lo)..<max(span.hi, col)
                    let a = (row - 1) * columns, b = row * columns
                    let first = range.map { tiles[a + $0] }.max()!
                    let last = range.map { tiles[b + $0] }.max()!
                    return range.allSatisfy { abs(tiles[a + $0] / first - tiles[b + $0] / last) < 0.10 }
                }) {
                    spans[i].lo = min(spans[i].lo, lo)
                    spans[i].hi = max(spans[i].hi, col)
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

    // Measure only the space outside the paper. Adding a whole page
    // to the original votes counts white twice and can hide a second
    // window. Comparing raw totals makes page turns look like moves.
    private func prepareOutside() {
        var pieces = [bounds]
        for frame in frames {
            pieces = pieces.flatMap { rect -> [CGRect] in
                let hit = rect.intersection(frame)
                guard !hit.isEmpty else { return [rect] }
                let (bottom, rest) = rect.divided(atDistance: hit.minY - rect.minY, from: .minYEdge)
                let (top, middle) = rest.divided(atDistance: rect.maxY - hit.maxY, from: .maxYEdge)
                let left = middle.divided(atDistance: hit.minX - rect.minX, from: .minXEdge).slice
                let right = middle.divided(atDistance: rect.maxX - hit.maxX, from: .maxXEdge).slice
                return [bottom, top, left, right].filter { !$0.isEmpty }
            }
        }
        // Leave narrow seams to the native perimeter guards. A
        // smaller sample has fewer than two votes at 1/32 scale.
        outside = pieces.filter { min($0.width, $0.height) * scale > 64 }
            .map { Outside(rect: $0) }
    }

    // A new window may appear between the initial scan and the
    // exterior probes. Reserve the paper’s share before assigning
    // votes to the desktop. Ambiguous light keeps full protection.
    private func unexpectedLight(_ zone: Outside) -> Bool {
        let area = zone.rect.width * zone.rect.height
        let white = zone.share * area
        // A partly occupied boundary cell can plausibly contain
        // either the paper or a second window. Ignore tiny controls,
        // but keep protecting a substantial unexplained patch.
        // A tiny seam may be only four samples across. One boundary
        // sample there must not prevent restoration of the whole display.
        let uncertainty = bounds.width * bounds.height * 0.01
        if white < uncertainty { return false }
        if zone.share > 0.12 { return true }
        let w = bounds.width / CGFloat(Self.columns), h = bounds.height / CGFloat(Self.rows)
        // Reserve the bright part of the panel but allow for ink.
        // Charging solid white for every slide would attribute the
        // bright faces of stationary neighbors to a new window.
        var possible: CGFloat = 0
        for i in tiles.indices {
            let cell = CGRect(x: CGFloat(i % Self.columns) * w, y: CGFloat(i / Self.columns) * h,
                              width: w, height: h)
            let part = cell.intersection(zone.rect)
            if part.isEmpty { continue }
            var remaining = (initialVotes ?? tiles)[i] * w * h
            for frame in frames {
                let paper = cell.intersection(frame)
                if !paper.isEmpty { remaining -= paper.width * paper.height * 0.85 }
            }
            possible += min(part.width * part.height, max(0, remaining))
        }
        return white > possible + min(area * 0.055, uncertainty)
    }

    private func watchRegion(_ i: Int) -> (CGRect, CGFloat) {
        if watchRow >= 0 && i >= watchCount {
            // Check opposite edges together. A drag that uncovers one
            // side and expands the other needs immediate protection.
            if i == watchCount { return (frames[checks[checkIndex].frame], 0) }
            let check = checks[checkIndex + i - watchCount - 1]
            return (check.rect, check.share)
        }
        guard !outside.isEmpty else { return (bounds, 1) }
        let index = watchRow < 0 ? measured + i : watchRow + i
        let zone = outside[index % outside.count]
        return (zone.rect, zone.share)
    }

    private func addSafetyZones() {
        for part in outside {
            // A shift beyond the native perimeter should trip even
            // when the remaining desktop spans most of the display.
            var rect = part.rect
            var baseline = part.share
            // A short presentation may span two participants. Give a
            // neighboring tile that fills the remaining column coverage
            // down to the desktop instead of a clipped patch.
            if frames.count == 1 && rect.height == frames[0].height && rect.height < bounds.height / 2 {
                rect = CGRect(x: rect.minX, y: 0, width: rect.width, height: bounds.height)
                baseline = max(baseline, 0.10)
            }
            let span = max(rect.width, rect.height) * scale
            let margin = min(0.055, 48 / span)
            if let zone = makeSafety(.change(baseline + margin)) {
                zone.frame = rect
                safety.addSublayer(zone)
            }
        }
    }

    // With less than two cells of light, neither axis necessarily
    // contains a full cell. Normalizing both profiles by their peak
    // then overestimates the extent. Use the centroid only as a seed.
    private func compactSeed() -> CGPoint? {
        guard frames.count == 1, !panelGrid, tiles.reduce(0, +) < 2 else { return nil }
        var center = CGPoint.zero
        var weight: CGFloat = 0
        // Ignore sparse text and icons: even a few votes far away
        // can shift the cross sections past the narrow side of a page.
        for (i, share) in tiles.enumerated() where share > 0.05 {
            center.x += (CGFloat(i % Self.columns) + 0.5) * share
            center.y += (CGFloat(i / Self.columns) + 0.5) * share
            weight += share
        }
        guard weight > 0 else { return nil }
        return CGPoint(x: center.x * bounds.width / (weight * CGFloat(Self.columns)),
                       y: center.y * bounds.height / (weight * CGFloat(Self.rows)))
    }

    private func projectCompactFrame(retry: Bool) -> Bool {
        let rect = CGRect(x: edges[0], y: edges[2], width: edges[1] - edges[0], height: edges[3] - edges[2])
        let cellArea = bounds.width * bounds.height / CGFloat(tiles.count)
        // A short, wide sheet can miss the weighted center. When the
        // projection loses more than a fifth of the coarse votes, try
        // once more from the midpoint of the perpendicular strip.
        guard edges[1] > edges[0], edges[3] > edges[2],
              rect.width * rect.height >= 0.8 * tiles.reduce(0, +) * cellArea else {
            // A dark photograph can cover both strips. Preserve the
            // full coarse bounds and use the usual edge search then.
            compact = retry ? .fallback : .project(CGPoint(x: rect.midX, y: rect.midY), retry: true)
            return false
        }
        compact = .refining
        frames[frameIndex] = rect.insetBy(dx: -Self.horizontalMargin, dy: -Self.verticalMargin)
        return true
    }

    private func refine(_ index: Int) {
        // Only expand the internal search area. Never display that padding.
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

    // Small sheets use native resolution throughout the fit. Sample
    // different parts of each side so a centered photo or a line of
    // text cannot by itself determine the final edge.
    private func fineStrip(_ i: Int) -> CGRect {
        let box = frames[frameIndex]
        // Portrait pages may straddle two columns without filling
        // either. Start wider there, then zoom down to 20 pixels.
        let portrait = box.height >= 0.9 * box.width
        let radius: CGFloat = [0, portrait ? min(420, box.width * 0.40) : 180, 56, 10 / scale][pass]
        // Ink can only shorten the projected distance. Shift the
        // search outward to avoid measuring the same text twice.
        let bias: CGFloat
        if case .refining = compact {
            bias = [0, radius * 0.40, 30, 0][pass]
        } else {
            bias = 0
        }
        let axis = min(i < 2 ? bounds.width : bounds.height, max(0, estimates[i] + (i.isMultiple(of: 2) ? -bias : bias)))
        let along = i < 2 ? box.height : box.width
        let length = min(along / 8, 64 / scale)
        let sideFraction: CGFloat = previous != nil ? 0.12 : (portrait ? 0.28 : 0.15)
        let fraction: CGFloat = i < 2 ? sideFraction : (portrait ? 0.44 : 0.25)
        // The lower middle of a camera tile often contains a face or nameplate.
        let position = panelGrid && i == 2 ? 0.84 : (pass == 2 ? max(0.24, fraction) : 1 - fraction)
        let middle = (i < 2 ? box.minY : box.minX) + along * position
        let strip = i < 2
            ? CGRect(x: axis - radius, y: middle - length / 2, width: 2 * radius, height: length)
            : CGRect(x: middle - length / 2, y: axis - radius, width: length, height: 2 * radius)
        return strip.intersection(panelGrid && pass == 1 ? box : bounds)
    }

    private func measureEdge(_ i: Int, strip: CGRect, share: CGFloat) {
        let low = i < 2 ? strip.minX : strip.minY
        let high = i < 2 ? strip.maxX : strip.maxY
        let end = i < 2 ? bounds.width : bounds.height
        if share >= 0.97 && (i.isMultiple(of: 2) ? low == 0 : high == end) {
            estimates[i] = i.isMultiple(of: 2) ? 0 : end
            if pass == 3 {
                edges[i] = estimates[i]
                pendingChecks.append(EdgeCheck(rect: strip, share: share, frame: frameIndex, side: i))
            }
            return
        }
        // Solid black or white cannot locate an edge in this strip.
        guard share > 0.03 && share < 0.97 else { return }
        let boundary = i.isMultiple(of: 2) ? high - (high - low) * share : low + (high - low) * share
        let snapped = (boundary * scale).rounded() / scale
        estimates[i] = snapped
        if pass == 3 {
            edges[i] = snapped
            pendingChecks.append(EdgeCheck(rect: strip, share: share, frame: frameIndex, side: i))
        }
    }

    private func beginFit(tryTemplate: Bool = true) {
        pendingChecks.removeAll()
        let r = frames[frameIndex]
        var box = r
        // An equal grid often shares all four insets. Verify each
        // predicted edge at native resolution before using it. A miss
        // costs a single batch and never exposes the provisional path.
        testingTemplate = tryTemplate && gridTemplate != nil
        if let previous {
            box = previous
        } else if testingTemplate, let gridTemplate {
            box = gridTemplate.offsetBy(dx: r.minX, dy: r.minY)
        } else if !panelGrid {
            box = r.insetBy(dx: Self.horizontalMargin, dy: Self.verticalMargin)
        }
        pass = testingTemplate || previous != nil ? 3 : 1
        estimates = [box.minX, box.maxX, box.minY, box.maxY]
    }

    // Check the immediate rim first. Beyond it, a thin white band
    // across a photo can be invisible in the full-display average.
    // Look one scan cell farther, at opposite ends of the same side.
    // Requiring both ends avoids treating a nearby button as a page.
    private func exteriorCheck(_ frame: CGRect, near: Bool) -> CompactFit? {
        let dx = near ? 4 / scale : bounds.width / CGFloat(Self.columns)
        let dy = near ? 4 / scale : bounds.height / CGFloat(Self.rows)
        // Keep the inner boundary on the measured physical pixel.
        // Rounding the entire strip to points can include a white
        // pixel on Retina, making a clean edge look like a leak.
        let w = near ? frame.width : ceil(frame.width * scale / 4) / scale
        let h = near ? frame.height : ceil(frame.height * scale / 4) / scale
        let strips = [
            CGRect(x: frame.minX - dx, y: frame.minY, width: dx, height: h),
            CGRect(x: frame.maxX, y: frame.minY, width: dx, height: h),
            CGRect(x: frame.minX, y: frame.minY - dy, width: w, height: dy),
            CGRect(x: frame.minX, y: frame.maxY, width: w, height: dy),
        ].map { $0.intersection(bounds) }.filter { !$0.isEmpty }
        return strips.isEmpty ? nil : .checking(strips, near ? .rim : .firstEnd)
    }

    private func verifyExterior(_ strip: CGRect, pass: ExteriorPass, share: CGFloat, on backdrop: CALayer) {
        // One uncovered pixel votes 25% in the rim. Farther out,
        // a continuation may contribute only one luma step.
        let bright = share > (pass == .rim ? 0.12 : 0.01)
        if bright && (pass == .firstEnd || pass == .oppositeEnd) {
            // Independent buttons can light both ends. A white band
            // across a photograph should continue through the middle.
            let r = frames[0]
            let vertical = strip.maxX <= r.minX || strip.minX >= r.maxX
            let dx = pass == .firstEnd ? r.maxX - strip.maxX : r.midX - strip.midX
            let dy = pass == .firstEnd ? r.maxY - strip.maxY : r.midY - strip.midY
            oppositeEnds.append(strip.offsetBy(dx: vertical ? 0 : dx, dy: vertical ? dy : 0))
        }
        let exposed = bright && (pass == .rim || pass == .middle)
        guard exposed || pending.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if exposed {
            rescan(backdrop)
            return
        }
        if pass == .rim {
            compact = exteriorCheck(frames[0], near: false)
        } else {
            let next: ExteriorPass = pass == .firstEnd ? .oppositeEnd : .middle
            compact = oppositeEnds.isEmpty ? nil : .checking(oppositeEnds, next)
            oppositeEnds.removeAll()
        }
        nextBatch()
    }

    private func advanceEdgePass() {
        if pass == 0 {
            if case let .project(_, retry) = compact {
                guard projectCompactFrame(retry: retry) else { return }
            } else {
                refine(frameIndex)
            }
            beginFit()
            return
        }
        if pass < 3 {
            pass += 1
            return
        }
        if pendingChecks.count == 4 && edges[1] > edges[0] && edges[3] > edges[2] {
            let fitted = CGRect(x: edges[0], y: edges[2],
                                width: edges[1] - edges[0], height: edges[3] - edges[2])
            if layout == .uniformGrid {
                let cell = frames[frameIndex]
                gridTemplate = fitted.offsetBy(dx: -cell.minX, dy: -cell.minY)
            } else if layout == .staggeredGrid {
                // Opposite panels in the same row often mirror their
                // outer margins. Try that position first, still requiring
                // all four native edges before accepting the shortcut.
                gridTemplate = nil
                let cell = frames[frameIndex]
                if cell.minX == 0 && frameIndex + 1 < frames.count {
                    let next = frames[frameIndex + 1]
                    if next.maxX == bounds.maxX && next.minY == cell.minY {
                        gridTemplate = CGRect(x: next.width - fitted.maxX, y: fitted.minY - cell.minY,
                                              width: fitted.width, height: fitted.height)
                    }
                }
            }
            if compact != nil { compact = exteriorCheck(fitted, near: true) }
            frames[frameIndex] = fitted
            // Callbacks may arrive out of order. Monitoring samples
            // each opposing pair together, even for separate panels.
            checks.append(contentsOf: pendingChecks.sorted { $0.side < $1.side })
        } else if previous != nil {
            unresolved = true
        } else if testingTemplate {
            beginFit(tryTemplate: false)
            return
        } else if panelGrid {
            // Bright cells above one another may be a single tall sheet.
            // Without a measured gap, retry the continuous layout using
            // the same votes. Never publish the failed grid hypothesis.
            layout = .document
            gridTemplate = nil
            checks.removeAll()
            frames = rectangles(allowGrid: false)
            frameIndex = 0
            pass = 0
            return
        } else {
            unresolved = true
        }
        frameIndex += 1
        pass = 0
        if panelGrid && frameIndex < frames.count { beginFit() }
    }

    private func addPerimeter(_ frame: CGRect, pixels: CGFloat, threshold: Float) {
        let w = pixels / scale
        let outer = frame.insetBy(dx: -64 / scale, dy: -64 / scale)
        // Extend the vertical strips past both corners for diagonal drags.
        let strips = [
            CGRect(x: frame.minX - w, y: outer.minY, width: w, height: outer.height),
            CGRect(x: frame.maxX, y: outer.minY, width: w, height: outer.height),
            CGRect(x: outer.minX, y: frame.minY - w, width: outer.width, height: w),
            CGRect(x: outer.minX, y: frame.maxY, width: outer.width, height: w),
        ]
        for strip in strips {
            let r = strip.intersection(bounds)
            if !r.isEmpty, let zone = makeSafety(.perimeter(threshold)) {
                zone.frame = r
                zone.mask?.frame = zone.bounds
                safety.addSublayer(zone)
            }
        }
    }

    private func advanceWatch() {
        // Checks are stored in pairs, horizontal then vertical.
        checkIndex = ((checkIndex / 2 + 1) * 2) % checks.count
    }

    private func acceptRetreat(_ result: EdgeRetreat) {
        let index = checks[checkIndex].frame
        let remaining = result.split.remainder
        frames[index] = remaining
        // Keep each probe on the surviving portion of its own side.
        for i in checks.indices where checks[i].frame == index {
            let side = checks[i].side
            let edge: CGRectEdge = [.minXEdge, .maxXEdge, .minYEdge, .maxYEdge][side]
            let vertical = side < 2
            let strip = remaining.divided(atDistance: 1 / scale, from: edge).slice
            let offset: CGFloat = (side.isMultiple(of: 2) ? -1 : 1) / scale
            let pair = strip.union(strip.offsetBy(dx: vertical ? offset : 0, dy: vertical ? 0 : offset))
                .intersection(bounds)
            let baseline: CGFloat = pair == strip ? 1 : 0.5
            checks[i] = EdgeCheck(rect: pair, share: baseline, frame: index, side: side)
        }
        let old = outside
        prepareOutside()
        for i in outside.indices {
            let zone = outside[i].rect
            // Retain existing baselines. Taking a fresh reading here
            // could normalize a second window arriving during the fit.
            let light = old.reduce(CGFloat.zero) { total, part in
                let overlap = zone.intersection(part.rect)
                return total + (overlap.isEmpty ? 0 : overlap.width * overlap.height * part.share)
            }
            outside[i].share = light / (zone.width * zone.height)
        }
        watchRow = 0
        // Fade the old path over the new one in a single alpha mask.
        // This preserves rounded cutouts and leaves the overlap solid.
        // Keep this local fade brief so the divider does not feel sticky.
        released.contentsScale = scale
        released.frame = bounds
        released.path = fill.path
        released.opacity = 0
        envelope.insertSublayer(released, above: fill)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.16
        released.add(fade, forKey: "release")
        updateMask()
    }

    private func updateMask() {
        let path = CGMutablePath()
        safety.sublayers = nil
        addSafetyZones()
        for frame in frames {
            // A narrow band catches a one-pixel extension even when a
            // photo crosses most of an edge. A wider, less sensitive
            // band bridges larger jumps without dimming nearby buttons.
            // A sheet can grow after the final edge sample but before
            // the exterior baseline. Cover jumps too small for the
            // coarse display guard without activating on a small icon.
            if frames.count == 1 {
                addPerimeter(frame, pixels: EdgeRetreat.guardPixels, threshold: 0.15)
            }
            addPerimeter(frame, pixels: 64, threshold: 0.040)
            addPerimeter(frame, pixels: 10, threshold: 0.020)
            // Only round a corner when four independent samples
            // agree. A square minus its inscribed quarter-circle has
            // area (1 - π/4) r². Reserve two luma steps for uncertainty.
            var radius: CGFloat = 0
            if let high = cornerShares.max(), let low = cornerShares.min(),
               high - low < 0.05, low > 0.75, high < 0.96 {
                let side = min(32 / scale, min(frame.width, frame.height) / 2)
                radius = side * sqrt((0.96 - high) / (1 - .pi / 4))
            }
            if radius > 0 {
                // The next slide can have square corners at exactly
                // the same edges. Protect new light in the cutouts in
                // the compositor without waiting for a callback.
                let side = ceil(radius * scale) / scale
                for x in [frame.minX, frame.maxX - side] {
                    for y in [frame.minY, frame.maxY - side] {
                        guard let guardLayer = makeSafety(.corner) else {
                            radius = 0
                            continue
                        }
                        guardLayer.frame = CGRect(x: x, y: y, width: side, height: side)
                        safety.addSublayer(guardLayer)
                    }
                }
                path.addRoundedRect(in: frame, cornerWidth: radius, cornerHeight: radius)
            } else {
                path.addRect(frame)
            }
        }
        fill.path = path
    }

    private func reveal(on backdrop: CALayer) {
        guard !unresolved, !frames.isEmpty else { return }
        updateMask()
        backdrop.mask = envelope
        cover.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        // Only the exterior changes opacity. Never animate the path.
        // Leave time for the edge checks without prolonging the
        // wait for adjacent faces after a slide appears.
        fade.duration = 0.25
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cover.add(fade, forKey: "settle")
    }

    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard value.isFinite, let backdrop, let i = sensors.firstIndex(of: layer) else { return }
        let share = min(1, max(0, value / Double(AreaThreshold.vote)))
        if retreat != nil {
            guard pending.remove(i) != nil else { return }
            retreat?.record(share, at: i)
            guard pending.isEmpty, var result = retreat else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let light = tiles.reduce(0, +) * bounds.width * bounds.height / CGFloat(tiles.count)
            let decision = result.next(previousInterior: lastInterior, initialLight: light,
                                       fullScreen: result.frame == bounds)
            switch decision {
            case .protect:
                start(on: backdrop)
                return
            case .measure:
                retreat = result
            case .keep, .release:
                if decision == .release { acceptRetreat(result) }
                retreat = nil
                advanceWatch()
            }
            nextBatch()
            return
        }
        if case let .checking(strips, phase) = compact {
            guard pending.remove(i) != nil else { return }
            verifyExterior(strips[i], pass: phase, share: share, on: backdrop)
            return
        }
        if samplingCorners {
            guard pending.remove(i) != nil else { return }
            cornerShares.append(share)
            if pending.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                nextBatch()
                CATransaction.commit()
            }
            return
        }
        if watching {
            let (_, expected) = watchRegion(i)
            guard pending.remove(i) != nil else { return }
            if watchRow < 0 {
                if measured + i < outside.count { outside[measured + i].share = share }
                guard pending.isEmpty else { return }
                measured += sensors.count
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if measured >= outside.count {
                    // Never adopt a newly arrived panel as the normal
                    // background if it appeared during the edge scan.
                    if outside.contains(where: { unexpectedLight($0) }) {
                        if initialVotes == nil { initialVotes = tiles }
                        rescan(backdrop)
                        CATransaction.commit()
                        return
                    }
                    reveal(on: backdrop)
                    watchRow = 0
                }
                nextBatch()
                CATransaction.commit()
                return
            }
            let edgeCheck = i > watchCount
            // One physical pixel in the final 20-pixel probe changes
            // the share by five points, above one quantization step.
            let delta = share - expected
            let changed: Bool
            if i == watchCount {
                lastInterior = share
                changed = false
            } else if edgeCheck {
                if delta < -0.03 { missingIndex = checkIndex + i - watchCount - 1 }
                changed = delta > 0.03
            } else {
                let span = max(layer.frame.width, layer.frame.height) * scale
                changed = delta > min(0.06, 54 / span)
            }
            if !changed {
                guard pending.isEmpty else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                watchRow = (watchRow + 1) % max(1, outside.count)
                if let missingIndex {
                    checkIndex = missingIndex
                    self.missingIndex = nil
                    let check = checks[missingIndex]
                    retreat = EdgeRetreat(frame: frames[check.frame], side: check.side, scale: scale)
                } else {
                    advanceWatch()
                }
                nextBatch()
                CATransaction.commit()
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // A one-pixel move behind a full-width photograph can
            // leave too little white in each coarse cell. Recheck the
            // last four edges first, but only for a measured small shift.
            let hint = edgeCheck && frames.count == 1 && delta > 0.03 && delta < 0.4
                ? frames.first : nil
            start(on: backdrop)
            previous = hint
            CATransaction.commit()
            return
        }
        guard pending.remove(i) != nil else { return }
        if startIndex < tiles.count {
            if startIndex + i < tiles.count { tiles[startIndex + i] = share }
            else { separators[startIndex + i - tiles.count] = share }
        } else if pass > 0 {
            measureEdge(i, strip: layer.frame, share: share)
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
            if case .project = compact {
                paper = share
            } else if outward {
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
                if let previous {
                    frames = [previous]
                    beginFit()
                } else {
                    frames = rectangles(allowGrid: true)
                    if let center = compactSeed() { compact = .project(center, retry: false) }
                    if panelGrid { beginFit() }
                }
            }
        } else {
            advanceEdgePass()
        }
        if watching {
            // A transient obstruction can hide an edge without changing
            // the total votes. Retry while the display is still covered.
            if unresolved || frames.isEmpty {
                rescan(backdrop)
                return
            }
            prepareOutside()
        }
        nextBatch()
    }
}
