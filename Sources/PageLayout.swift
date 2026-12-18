import Foundation

/// All geometry here is in physical pixels, including on Retina screens.
/// Coarse cells are evidence for a search, never a bitmap to display.
struct PageLayout {
    static let columns = 6
    static let rows = 3
    let bounds: CGRect

    private var dx: CGFloat { bounds.width / CGFloat(Self.columns) }
    private var dy: CGFloat { bounds.height / CGFloat(Self.rows) }

    private func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
        CGRect(
            x: CGFloat(x) * dx, y: CGFloat(y) * dy,
            width: CGFloat(w) * dx, height: CGFloat(h) * dy
        ).integral.intersection(bounds)
    }

    private var grid: [CGRect] {
        (0..<Self.rows).flatMap { y in (0..<Self.columns).map { box($0, y, 1, 1) } }
    }

    // Two full-height boundaries share the last batch of probes.
    // They separate aligned tiles from a photo spanning one document.
    var cells: [CGRect] {
        grid + [2, 4].map { CGRect(x: floor(CGFloat($0) * dx) - 8, y: 0, width: 16, height: bounds.height) }
    }

    struct Search {
        let limit: CGRect
        let seed: CGRect
        var cutoffs: [Double] = [0.19, 0.19, 0.19, 0.19]
        var compact = false
    }

    /// Two columns per camera tile. When the outer rows exhibit
    /// complementary light tiles, the middle row can cross both rows
    /// of a centered meeting. Keep those tiles independent.
    private func meeting(_ votes: [Double], dividers: [Double]) -> [Search]? {
        let pairs = stride(from: 0, to: votes.count, by: 2).map { min(votes[$0], votes[$0 + 1]) }
        let top = Set((0..<3).filter { pairs[$0] >= 0.21 })
        let bottom = Set((0..<3).filter { pairs[$0 + 6] >= 0.21 })
        // The middle row may contain two slides flanking a dark
        // participant. Require support on both axes before splitting
        // a document that just happens to contain a dark photograph.
        if top == [1], bottom == [1], max(pairs[1], pairs[7]) > 0.4,
            [0, 2, 6, 8].allSatisfy({ max(votes[2 * $0], votes[2 * $0 + 1]) < 0.06 }),
            min(votes[7], votes[10]) > 0.30, pairs[4] < 0.42,
            abs(votes[7] - votes[10]) < 0.12
        {
            let endTiles = [box(2, 0, 2, 1), box(2, 2, 2, 1)].map {
                let area = $0.insetBy(dx: 0, dy: -ceil(dy / 7)).intersection(bounds)
                return Search(limit: area, seed: $0.insetBy(dx: floor(dx / 2), dy: 0))
            }
            return endTiles
                + [box(0, 1, 3, 1), box(3, 1, 3, 1)].map {
                    Search(
                        limit: $0,
                        seed: CGRect(
                            x: $0.minX == 0 ? 0 : $0.minX + ceil(dx * 0.65), y: $0.minY + floor(dy / 6),
                            width: $0.width - ceil(dx * 0.65), height: $0.height - 2 * floor(dy / 6)),
                        cutoffs: [0.12, 0.12, 0.12, 0.12])
                }
        }
        // Eight participants surrounding a single dark center.
        if pairs[4] < 0.25, pairs[1] > 0.70, pairs[7] > 0.70,
            [0, 2, 6, 8].allSatisfy({ (0.20...0.50).contains(pairs[$0]) }),
            [1, 4, 7, 10, 13, 16].allSatisfy({ votes[$0] > 0.75 })
        {
            return (0..<3).flatMap { row in
                (0..<3).compactMap { col -> Search? in
                    if col == 1 && row == 1 { return nil }
                    let tile = box(col * 2, row, 2, 1)
                    let area =
                        (col == 1 ? tile.insetBy(dx: floor(dx / 4), dy: 0) : tile.insetBy(dx: -ceil(dx / 4), dy: 0))
                        .intersection(bounds)
                    return Search(limit: area, seed: tile.insetBy(dx: floor(dx / 2), dy: 0))
                }
            }
        }
        let twoRows =
            !top.isEmpty && !bottom.isEmpty && top.isDisjoint(with: bottom)
            && top.union(bottom).allSatisfy { pairs[$0 + 3] >= 0.13 }
        if twoRows {
            return [top, bottom].enumerated().flatMap { row, columns in
                columns.sorted().map { col in
                    let tile = box(col * 2, row, 2, 2).insetBy(dx: -dx / 3, dy: 0)
                    let region = CGRect(
                        x: tile.minX, y: bounds.midY + (row == 0 ? -dy * 1.5 : -dy * 0.025), width: tile.width,
                        height: dy * 1.525
                    ).integral.intersection(bounds)
                    return Search(limit: region, seed: region)
                }
            }
        }
        let tiles = pairs.indices.filter { pairs[$0] > 0.52 }
        // Aligned continuous bands above and below a dark picture
        // are a single sheet. A missing corner, on the other hand,
        // is evidence for separate meeting tiles.
        let columns = Set(tiles.map { $0 % 3 })
        let rows = Set(tiles.map { $0 / 3 })
        let solidBands =
            columns.count > 1 && columns.count * rows.count == tiles.count
            && rows.count > 1 && columns.max()! - columns.min()! + 1 == columns.count
            && columns.allSatisfy({ $0 == 2 || !columns.contains($0 + 1) || dividers[$0] > 0.10 })
        guard tiles.count >= 2, tiles.count < 9, !solidBands,
            pairs.indices.allSatisfy({ tiles.contains($0) || max(votes[$0 * 2], votes[$0 * 2 + 1]) < 0.09 }),
            columns.count > 1 || (tiles.count == 2 && tiles.last! - tiles.first! == 6)
        else { return nil }
        return tiles.map { i in
            let tile = box(i % 3 * 2, i / 3, 2, 1)
            return Search(limit: tile, seed: tile)
        }
    }

    func searches(_ samples: [Double]) -> [Search] {
        let votes = Array(samples.dropLast(2))
        if let tiles = meeting(votes, dividers: Array(samples.suffix(2))) { return tiles }
        let grid = self.grid
        let strong = votes.indices.filter { votes[$0] >= 0.09 }
        guard !strong.isEmpty else { return [] }
        var groups = [[Int]]()
        for col in 0..<Self.columns {
            let members = strong.filter { $0 % Self.columns == col }
            guard !members.isEmpty else { continue }
            if let prev = groups.last?.last, col > prev % Self.columns + 1 {
                groups.append([])
            }
            if groups.isEmpty { groups.append([]) }
            groups[groups.count - 1] += members
        }
        func extent(_ indices: [Int]) -> CGRect {
            indices.reduce(CGRect.null) { $0.union(grid[$1]) }
        }
        func tapers(_ span: CGRect) -> Bool {
            let levels = strong.filter { span.contains(CGPoint(x: grid[$0].midX, y: grid[$0].midY)) }.map {
                votes[$0]
            }
            return levels.count >= 2 && levels.max()! - levels.min()! >= 0.10
        }
        var seeds = [CGRect]()
        for group in groups {
            let seed = extent(group)
            // A sloped band can completely obscure one column.
            // The narrow fragment beside it tapers across at least
            // two rows. Do not bridge isolated, solid thumbnails
            // just because their heights differ.
            if let last = seeds.last,
                min(seed.width, last.width) < dx * 1.5, max(seed.width, last.width) >= dx * 1.9,
                votes.max()! > 0.6,
                tapers(seed.width < last.width ? seed : last)
                    && seed.intersects(last.insetBy(dx: -bounds.width, dy: 0))
            {
                seeds[seeds.count - 1] = last.union(seed)
            } else {
                seeds.append(seed)
            }
        }
        return seeds.indices.map { index in
            let seed = seeds[index]
            let l = index == 0 ? bounds.minX : floor((seeds[index - 1].maxX + seed.minX) / 2)
            let r = index == seeds.count - 1 ? bounds.maxX : floor((seeds[index + 1].minX + seed.maxX) / 2)
            let limits = CGRect(x: l, y: 0, width: r - l, height: bounds.height)
            let sparse = votes.indices.filter {
                votes[$0] > 0.01 && limits.contains(CGPoint(x: grid[$0].midX, y: grid[$0].midY))
            }
            let support = extent(sparse)
            let clip = support.insetBy(dx: -ceil(dx / 6), dy: -ceil(dy / 6)).intersection(limits)
            // Faint margins beside a bright core can be a tapering
            // sliver of paper. Measure that side even at low coverage.
            let many = seeds.count > 1
            var levels = [Double](repeating: many ? 0.045 : 0.085, count: 4)
            // A phone screenshot may end in a dark photo with only
            // thin white rails continuing down to its lower corners.
            if !many && seed.width <= 2 * dx && seed.height >= 3 * dy {
                levels[2] = 0.015
            }
            for side in 0...1 where !many {
                let edgeX = side == 0 ? support.minX : support.maxX
                let edge = sparse.filter { abs(grid[$0].midX - edgeX) < dx }
                let peak = edge.map { votes[$0] }.max() ?? 0
                if peak < 0.24 && support.width <= 2 * dx && support.height <= 2 * dy {
                    levels[side] = 0.015
                } else if peak < 0.40 && (edge.count == 1 || edge.count == 2 && peak > 0.07) && seed.height >= 2 * dy
                {
                    levels[side] = 0.015
                } else if peak < 0.14 && edge.count >= 2 && seed.width >= dx * 4 {
                    levels[side] = 0.27
                }
            }
            return Search(
                limit: clip, seed: seed.intersection(clip), cutoffs: levels,
                compact: support.width <= 2 * dx && support.height <= 2 * dy)
        }
    }

    // A partial sample on the short axis can trip an entire narrow
    // margin. Keep at least 64 samples there (or every physical pixel).
    // Both the baseline probe and the live guard use the same grid.
    static func guardScale(_ zone: CGRect) -> Double {
        let span = min(zone.width, zone.height)
        if span >= 512 { return 0.125 }
        if span >= 256 { return 0.25 }
        if span >= 128 { return 0.5 }
        return 1
    }

    func guardLimit(_ zone: CGRect, share: Double) -> Double {
        // A single luma step in a large empty panel can already be
        // nearly 1% of the display. On busy or smaller panels keep a
        // second step of headroom so changing captions do not flash.
        let large = zone.width * zone.height >= bounds.width * bounds.height / 3
        return share + (large && share == 0 ? 0.015 : 0.035)
    }

    /// Protect the first column even when it is half photo. The next
    /// 12px catch a small scroll (1/12 > 6%). Horizontal bands include
    /// both corners so diagonal motion cannot expose a white square.
    func protectionBands(_ pages: [CGRect]) -> [(CGRect, CGFloat)] {
        var bands = [(CGRect, CGFloat)]()
        for page in pages {
            for side in PageEdges.edges {
                let horizontal = side == .minYEdge || side == .maxYEdge
                let strip = page.insetBy(dx: -13, dy: horizontal ? -13 : 0)
                    .divided(atDistance: 13, from: side).slice.intersection(bounds)
                if strip.isEmpty { continue }
                let length = horizontal ? strip.height : strip.width
                let (rest, first) = strip.divided(atDistance: length - 1, from: side)
                // Only cut out the actual overlap. A neighbor touching
                // a corner must never disable a whole straight edge.
                for (band, level) in [(first, CGFloat(0.20)), (rest, CGFloat(0.06))] where !band.isEmpty {
                    bands += PageLayout(bounds: band).outside(pages).map { ($0, level) }
                }
            }
        }
        return bands
    }

    /// Partition the complement. Even overlapping pages receive just
    /// one shade, and no observation of an outer gap includes the page.
    func outside(_ pages: [CGRect]) -> [CGRect] {
        pages.reduce([bounds]) { pieces, frame in
            pieces.flatMap { rect -> [CGRect] in
                let hit = rect.intersection(frame)
                guard !hit.isEmpty else { return [rect] }
                let (bottom, rest) = rect.divided(atDistance: hit.minY - rect.minY, from: .minYEdge)
                let (top, middle) = rest.divided(atDistance: rect.maxY - hit.maxY, from: .maxYEdge)
                let left = middle.divided(atDistance: hit.minX - rect.minX, from: .minXEdge).slice
                let right = middle.divided(atDistance: rect.maxX - hit.maxX, from: .maxXEdge).slice
                return [bottom, top, left, right].filter { !$0.isEmpty }
            }
        }
    }
}

/// Search for four straight transitions. A line crossing a photo need
/// only see a continuous margin, not a majority of white pixels.
struct PageEdges {
    private let box: CGRect
    private let seed: CGRect
    private var low = [Int](repeating: 0, count: 4)
    private var high: [Int]
    private let cutoffs: [Double]
    private let compact: Bool

    init(_ area: PageLayout.Search) {
        seed = area.seed
        box = area.limit
        high = [seed.maxX - box.minX, box.maxX - seed.minX, seed.maxY - box.minY, box.maxY - seed.minY].map {
            max(0, Int($0) - 1)
        }
        cutoffs = area.cutoffs
        compact = area.compact
    }

    static let edges: [CGRectEdge] = [.minXEdge, .maxXEdge, .minYEdge, .maxYEdge]
    var done: Bool { low == high }
    // Avoid diluting a triangular sliver below a single luma bin
    // when a small sheet contains artwork touching an outer edge.
    private func midpoint(_ i: Int) -> Int {
        let mid = (low[i] + high[i]) / 2
        if cutoffs[i] < 0.02 && i < 2 && compact {
            return min(mid, low[i] + 159)
        }
        return mid
    }

    // Inside a typical 16px document margin, use a single physical
    // line. Wider votes here can jump across the rail into the photo.
    private static let fineSpan = 14

    var queries: [CGRect] {
        low.indices.map { i in
            let mid = midpoint(i)
            let begin = high[i] - low[i] > Self.fineSpan ? low[i] : mid
            let region =
                i < 2
                ? CGRect(x: box.minX, y: seed.minY, width: box.width, height: seed.height)
                : CGRect(x: seed.minX, y: box.minY, width: seed.width, height: box.height)
            let edge = Self.edges[i]
            return region.divided(atDistance: CGFloat(begin), from: edge).remainder.divided(
                atDistance: CGFloat(mid - begin + 1), from: edge
            ).slice
        }
    }
    mutating func advance(_ votes: [Double]) {
        for i in low.indices where low[i] < high[i] {
            let mid = midpoint(i)
            let broad = high[i] - low[i] > Self.fineSpan
            if votes[i] >= (broad ? cutoffs[i] * 0.58 : cutoffs[i]) {
                high[i] = mid
            } else if broad {
                // A dark vote still hides sub-bin white edges. Keep a
                // small overlap for rounding and a wider one for weak
                // positive votes from a diagonal wedge. These bounds
                // keep the 36 compact-band positions without padding.
                low[i] = mid + 1 - Int(ceil(Double(mid - low[i] + 1) * (votes[i] == 0 ? 0.09 : 0.36)))
            } else {
                low[i] = mid + 1
            }
        }
    }
    var frame: CGRect {
        guard CGFloat(low[0] + low[1]) < box.width, CGFloat(low[2] + low[3]) < box.height else { return .null }
        return CGRect(
            x: box.minX + CGFloat(low[0]), y: box.minY + CGFloat(low[2]),
            width: box.width - CGFloat(low[0] + low[1]), height: box.height - CGFloat(low[2] + low[3]))
    }
}
