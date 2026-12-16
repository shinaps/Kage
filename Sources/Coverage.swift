// The renderer gets a count, never coordinates, labels or a per-pixel map.
struct Coverage: Equatable, Sendable {
    let width: Int
    let height: Int
    fileprivate(set) var paperTiles = 0
    private var edgeTiles = 0

    // Estimate only the fractional edges that could change a switch.
    fileprivate mutating func measureEdges(_ luma: [UInt8], raw: [UInt8]) {
        edgeTiles = 0
        let area = raw.count
        // One column and row lost from a 72 × 45 tile sheet is 116
        // tiles on a 4K display. Bound the uncertainty to 0.4 percentage
        // points, even on a very fragmented desktop.
        let limit = area / 250
        let target = paperTiles * 100 < area * 8 ? 8 : 10
        let deficit = (area * target + 99) / 100 - paperTiles
        guard deficit > 0, deficit <= limit else { return }

        func touchesPaper(_ i: Int, x: Int) -> Bool {
            // The downsampled edge can contain as little as a quarter
            // white. Measure its rise above the next exterior sample so
            // a flat gray sidebar contributes nothing.
            func rises(_ step: Int, at index: Int) -> Bool {
                guard raw[index + step] > 0, raw[index - step] == 0 else { return false }
                let background = Int(luma[index - step])
                return background < 255 && 4 * (Int(luma[index]) - background) >= 255 - background
            }
            // A corner is diluted along both axes. Count it only when
            // the two neighboring edge samples slope toward the same
            // paper tile. Never assume a color beyond the display.
            func corner(_ dx: Int, _ dy: Int) -> Bool {
                raw[i + dx] == 0 && raw[i + dy] == 0 &&
                    rises(dx, at: i + dy) && rises(dy, at: i + dx)
            }
            let horizontal = x > 0 && x + 1 < width
            let vertical = i >= width && i + width < area
            return (horizontal && (rises(1, at: i) || rises(-1, at: i))) ||
                   (vertical && (rises(width, at: i) || rises(-width, at: i))) ||
                   (horizontal && vertical && (corner(1, width) || corner(-1, width) ||
                                                corner(1, -width) || corner(-1, -width)))
        }

        for i in raw.indices where raw[i] == 0 && touchesPaper(i, x: i % width) {
            edgeTiles += 1
            if edgeTiles == deficit { return }
        }
    }

    func needsUniformShade(previous: Bool) -> Bool {
        // Enter at one tenth of a display. Leave below 8% so scrolling
        // text past the cutoff does not flash the surrounding desktop.
        let area = width * height
        return area > 0 && (paperTiles + edgeTiles) * 100 >= area * (previous ? 8 : 10)
    }
}

struct Detector {
    // A 16 pt sample must reach 178 in sRGB. Use a lower neighborhood
    // threshold for dark print on a bright page, then ignore tiny highlights.
    private static let threshold: UInt8 = 178
    private static let bannerTiles = 9
    private var previous: Coverage?
    private var previousLight: [UInt8] = []

    mutating func analyze(bgra: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int) -> Coverage {
        var values = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = bgra.advanced(by: y * stride)
            for x in 0..<width {
                let p = row.advanced(by: x * 4)
                values[y * width + x] = UInt8((19 * Int(p[0]) + 183 * Int(p[1]) + 54 * Int(p[2])) >> 8)
            }
        }
        return segment(values, width: width, height: height)
    }

    mutating func segment(_ luma: [UInt8], width: Int, height: Int) -> Coverage {
        if let previous, previous.width == width, previous.height == height, previousLight == luma {
            return previous
        }
        previousLight = luma
        let coverage = Self.measure(luma, width: width, height: height)
        previous = coverage
        return coverage
    }

    private static func measure(_ luma: [UInt8], width: Int, height: Int) -> Coverage {
        var result = Coverage(width: width, height: height)
        guard hasNeighbors(luma, width: width) else { return result }
        var shape = [UInt8](repeating: 0, count: width * height)
        // One column sum per x covers the last five rows. Two zero columns
        // at either end keep edge samples in bounds without padding the area.
        // Even an all-white 5x5 patch fits in UInt16.
        var columns = [UInt16](repeating: 0, count: width + 4)
        // The banner connections below can only fill gaps between accepted
        // tiles. Nothing before the first or beyond the last one can join
        // a component, including on a mostly dark 4K display.
        var start = 0, end = 0
        for row in 0..<(height + 2) {
            if row < height {
                let offset = row * width
                for x in 0..<width { columns[x + 2] &+= UInt16(luma[offset + x]) }
            }
            if row >= 5 {
                let offset = (row - 5) * width
                for x in 0..<width { columns[x + 2] &-= UInt16(luma[offset + x]) }
            }
            guard row >= 2 else { continue }
            let y = row - 2
            let rows = min(height, y + 3) - max(y - 2, 0)
            for x in 0..<width {
                if luma[y * width + x] < Self.threshold { continue }
                let sum = Int(columns[x] &+ columns[x + 1] &+ columns[x + 2]
                    &+ columns[x + 3] &+ columns[x + 4])
                let area = rows * (min(width, x + 3) - max(0, x - 2))
                let i = y * width + x
                guard sum >= 94 * area else { continue }
                if end == 0 { start = i }
                end = i + 1
                shape[i] = 1
                // The lower end proves that a thin bright margin belongs
                // to a sheet. Walk back only over continuous bright tiles,
                // leaving unsupported strokes and dark separators alone.
                if y > 1 && shape[i - width] == 0 && luma[i - width] >= Self.threshold {
                    var top = i - width
                    while top >= width && i - top <= bannerTiles * width &&
                            shape[top] == 0 && luma[top] >= Self.threshold { top -= width }
                    if shape[top] == 1 {
                        for j in Swift.stride(from: top + width, to: i, by: width) { shape[j] = 1 }
                    }
                }
            }
        }
        let active = start..<end
        connectMargins(&shape, luma: luma, width: width, active: active)
        // 1 is an unvisited sample. Only components covering roughly
        // 96 × 96 pt or more contribute to the display-wide decision.
        for i in active where shape[i] == 1 {
            let component = consume(i, in: &shape, width: width)
            guard component.count >= 36 else { continue }
            result.paperTiles += component.count
            for run in component.spans {
                for j in run { shape[j] = 2 }
            }
        }
        result.measureEdges(luma, raw: shape)
        return result
    }

    // A pair across a row wrap only costs an extra pass.
    private static func hasNeighbors(_ light: [UInt8], width: Int) -> Bool {
        for i in light.indices where light[i] >= threshold {
            if i > 0 && light[i - 1] >= threshold { return true }
            if i >= width && light[i - width] >= threshold { return true }
        }
        return false
    }

    private struct Component {
        var spans: [Range<Int>] = []
        var count = 0
    }

    private static func consume(_ start: Int, in cells: inout [UInt8], width: Int) -> Component {
        var component = Component()
        func appendSpan(at i: Int) {
            let row = i - i % width
            var left = i, end = i + 1
            while left > row && cells[left - 1] == 1 { left -= 1 }
            while end < row + width && cells[end] == 1 { end += 1 }
            for j in left..<end { cells[j] = 0 }
            component.spans.append(left..<end)
            component.count += end - left
        }
        appendSpan(at: start)
        var read = 0
        while read < component.spans.count {
            let run = component.spans[read]
            read += 1
            for i in run {
                if i >= width, cells[i - width] == 1 { appendSpan(at: i - width) }
                if i + width < cells.count, cells[i + width] == 1 { appendSpan(at: i + width) }
            }
        }
        return component
    }

    // A 10 pt white margin can land between two 16 pt samples. Both
    // samples then fall below the paper threshold. Require a continuous
    // ridge brighter than BOTH sides at a matching paper edge. A plain
    // gray separator between independent sheets must not connect them.
    private static func connectMargins(_ shape: inout [UInt8], luma: [UInt8], width: Int, active: Range<Int>) {
        guard width >= 7, shape.count >= 3 * width else { return }
        for top in active.clamped(to: 0..<(shape.count - 2 * width)) where shape[top] == 1 && shape[top + width] == 0 {
            let x = top % width
            // At a display boundary there is no outside neighbor. Treat
            // only the missing samples as dark and still check the inside.
            func sample(_ pixels: [UInt8], _ i: Int, _ dx: Int) -> Int {
                (0..<width).contains(x + dx) ? Int(pixels[i + dx]) : 0
            }
            // At a partially sampled banner edge, only the bright margin
            // may survive on the last row. Infer its side from the adjoining
            // sheet, but only for a single tip attached to that sheet.
            func side(at i: Int, toward step: Int) -> Int {
                let left = sample(shape, i, -1), right = sample(shape, i, 1)
                guard left == 0, right == 0, shape.indices.contains(i + step),
                      shape[i + step] == 1 else { return left - right }
                return sample(shape, i + step, -1) - sample(shape, i + step, 1)
            }
            let direction = side(at: top, toward: -width)
            guard abs(direction) == 1 else { continue }
            var bottom = top + width
            while bottom < shape.count && bottom - top <= bannerTiles * width && shape[bottom] == 0 {
                bottom += width
            }
            guard bottom < shape.count, shape[bottom] == 1,
                  side(at: bottom, toward: width) == direction else { continue }
            let gap = stride(from: top + width, to: bottom, by: width)
            // Ignore partially covered rows at the two ends, where the
            // paper contributes more light than the narrow margin.
            guard bottom - top >= 4 * width, gap.allSatisfy({ i in
                let peak = max(Int(luma[i]), sample(luma, i, direction))
                if i == top + width || i == bottom - width { return peak >= 75 }
                return peak >= 75 && peak >= 48 + max(sample(luma, i, -2 * direction), sample(luma, i, 3 * direction))
            }) else { continue }
            for i in gap { shape[i] = 1 }
        }
    }
}
