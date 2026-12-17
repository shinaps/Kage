import AppKit
import QuartzCore

/// Build a live coverage mask in the compositor. The app never receives
/// page pixels or reuses an outline from an earlier frame.
@MainActor
enum PageMask {
    // Require dense paper across three consecutive pixels. A thin
    // caption counts, but sparse text above a page must not extend it.
    static let rowDepth: [CGFloat] = [1, 1]
    static let columnDepth: [CGFloat] = [1, 2]
    // Cover a tall photograph, or a short isolated caption below it.
    // Rows determine the exact top and bottom. Limit their horizontal
    // reach so opposing meeting tiles cannot fill an empty middle tile.
    static let grow: [CGFloat] = [-1, 2, -4, 8, -16, 21, -15]
    static let trim: [CGFloat] = [-1, 2, -1]
    static let rowWidth: [CGFloat] = [1, 2, 2]
    // The sweep must close a long line of ink but stop before a
    // 1,200 px participant and its two 40 px gutters (80 cells).
    // Keep the partially filled first cell until the local paper
    // vote and native columns clip it to the actual left edge.
    static let rowGrow: [CGFloat] = [-1, 2, -4, 8, -16, 31, -19]
    static let rowTrim: [CGFloat] = [-1, 2, -4, 8, -16, 24, -18]
    // Within a dense row, bridge small gaps between words while
    // keeping a dark tile clear even in a half-size meeting window.
    static let textGrow: [CGFloat] = [1, -2, 4, -8, 5]
    static let textTrim: [CGFloat] = [1, -2, 4, -7, 5]
    // Close runs up to 32 pixels tall (a bold heading or badge).
    // The symmetric reach fits the guard band even at a screen edge.
    static let lineGap: [CGFloat] = [1, -2, 4, -8, 11, -6]
    // Only the projected coordinate is compressed. Native edges and
    // cell offsets are specified in physical pixels at both scales.
    static let cell = CGSize(width: 16, height: 16)

    // Sample broad paper at eight-cell intervals. Only panels with
    // support across nearly half of a 4K screen can bridge a completely
    // dark row. Narrow meeting tiles use their own row evidence.
    static let widthProof: [CGFloat] = [8, 16, 24, 24, 40]
    static let photoTrim: [CGFloat] = [1, -2, 1]
    // Evidence for thin vertical paper margins has to persist along a
    // column. Isolated headings and controls are not enough to join tiles.
    static let marginDepth: [CGFloat] = [-1, 2, -3, 2]
    static let marginGrow: [CGFloat] = [-1, 2, -4, 8, -16, 32, -64, 32]
    static let marginTrim: [CGFloat] = [-1, 2, -4, 8, -16, 32, -48, 38]
    static let contrastOffset: CGFloat = 320
    // A 600 px meeting tile or a detached heading cannot establish
    // support for a photograph. A 700 px document still can.
    static let contrastWidth: [CGFloat] = [1, 2, 4, 8, 16, 9]
    static let photoStep: CGFloat = 32

    static func make(bounds localBounds: CGRect, scale: CGFloat, paper: NSObject,
                     filter: (String, [String]) -> NSObject?,
                     matrix: ([Float], Bool) -> NSObject?,
                     probe: ([NSObject], Double) -> CALayer) -> CALayer? {
        let live = CALayer()
        let white: [Float] = [0, 0, 0, 0, 1]
        let zeros = [Float](repeating: 0, count: 15)
        let alpha: [Float] = [0, 0, 0, 1, 0]
        // Demand actual paper in each column. This also rejects gray
        // sidebars without another full-screen blurred coverage layer.
        guard let material = matrix(zeros + [210, 710, 80, 0, -370], false),
              let column = matrix(zeros + [210, 710, 80, 0, -657], false),
              let gray = matrix(alpha + alpha + alpha + white, true),
              let half = matrix(zeros + [0, 0, 0, 0.5, 0], true),
              let both = matrix(zeros + [0, 0, 0, 16, -10], true),
              let inverse = matrix(zeros + [0, 0, 0, -1, 1], true) else { return nil }

        func resize(width: CGFloat, height: CGFloat) -> NSObject? {
            guard let f = filter("lanczosResize", ["inputScale", "inputAspectRatio"]) else { return nil }
            f.setValue(height, forKey: "inputScale")
            f.setValue(width / height, forKey: "inputAspectRatio")
            return f
        }
        // Rows need high occupancy to reject text. The lower column
        // cutoff keeps ink inside a page from opening holes in the tint.
        guard let binary = matrix(zeros + [0, 0, 0, 1000, -500], true),
              let rowInk = matrix(zeros + [-1000, 0, 0, 0, 740], true),
              // A single pixel of paper can remain in a 16 px cell.
              // In the half-cell sample, 7.5% separates that edge from
              // the Lanczos fringe of the neighbouring meeting tile.
              let localInk = matrix(zeros + [-1000, 0, 0, 0, 75], true),
              let ink = matrix(zeros + [-1000, 0, 0, 0, 340], true) else { return nil }
        // Keep a guard cell around the mask so the phase shift can
        // recover the first pixels without copying a neighbouring vote.
        let unit = 1 / scale
        let padded = CGRect(x: 0, y: 0, width: localBounds.width + 2 * cell.width * unit,
                            height: localBounds.height + 2 * cell.height * unit)
        // A zero-radius shadow supplies a second sample of binary coverage.
        // It is never applied to the tint or to the underlying desktop.
        func shifted(_ source: CALayer, in grid: CGRect, x: CGFloat, y: CGFloat) -> CALayer {
            let result = CALayer()
            result.frame = grid
            result.masksToBounds = true
            source.shadowColor = NSColor.black.cgColor
            source.shadowOffset = CGSize(width: x * unit, height: y * unit)
            source.shadowOpacity = 1
            source.shadowRadius = 0
            result.addSublayer(source)
            return result
        }

        // A row determines the top and bottom boundaries. A column
        // determines the left and right boundaries. Keep that coordinate
        // native while projecting along the other one in cells.
        func axis(horizontal: Bool) -> CALayer? {
            let stride: CGFloat = horizontal ? cell.width : cell.height
            let grid = CGRect(x: 0, y: 0,
                              width: horizontal ? padded.width / stride : padded.width,
                              height: horizontal ? padded.height : padded.height / stride)
            func advance(_ source: CALayer, by step: CGFloat, across: Bool = false) -> CALayer {
                let dx = horizontal != across
                return shifted(source, in: grid, x: dx ? step : 0, y: dx ? 0 : step)
            }
            let sx = grid.width / padded.width
            let sy = grid.height / padded.height
            guard let down = resize(width: sx, height: sy) else { return nil }
            // Sample the backdrop in window coordinates. Resize its binary
            // result instead of caching the backdrop in an offscreen layer.
            // Each Lanczos pass introduces one pixel of phase even
            // along the native dimension. Align that axis in the small
            // buffer before composing the full-size mask.
            guard let align = filter("chromaticAberration", ["inputRedOffset", "inputExtendEdges"]) else { return nil }
            let phase = 2 / scale
            let offset = horizontal ? CGPoint(x: 0, y: phase) : CGPoint(x: phase, y: 0)
            align.setValue(NSValue(point: offset), forKey: "inputRedOffset")
            align.setValue(true, forKey: "inputExtendEdges")
            let sample = probe([horizontal ? material : column, down, gray, align, horizontal ? rowInk : ink], 1)
            sample.frame = padded
            var seed = CALayer()
            seed.frame = grid
            seed.masksToBounds = true
            seed.addSublayer(sample)
            // Check neighbouring cells before joining marks. Sparse
            // text must not establish a page edge in either direction.
            let inside = horizontal ? rowWidth : columnDepth
            for step in inside { seed = advance(seed, by: step) }
            if horizontal {
                for step in rowDepth { seed = advance(seed, by: step, across: true) }
            }
            seed.filters = [inverse]
            if horizontal {
                // Restore every row of the accepted run. Restoring
                // only the endpoints would leave a gap in short captions.
                for step in rowDepth { seed = advance(seed, by: -step, across: true) }
            }
            // Closing joins small breaks in the paper.
            // A gap wider than the sweep stays clear across its entire
            // width, including the centre of a dark meeting tile.
            for step in horizontal ? rowGrow : grow { seed = advance(seed, by: step) }
            seed.filters = [inverse]
            for step in horizontal ? rowTrim : trim { seed = advance(seed, by: step) }
            seed.filters = [inverse]
            if horizontal {
                // The density test rejects bright headings outside a page.
                // A second, less strict pass requires local paper even on
                // the last line, where there is no lower margin to sample.
                // Centre that vote between cells to keep the last partial
                // cell without spreading both edges into a narrow gutter.
                guard let alignText = filter("chromaticAberration", ["inputRedOffset", "inputExtendEdges"]) else { return nil }
                alignText.setValue(NSValue(point: CGPoint(x: 0.5 / scale, y: phase)), forKey: "inputRedOffset")
                alignText.setValue(true, forKey: "inputExtendEdges")
                let face = probe([material, down, gray, alignText, localInk], 1)
                face.frame = padded
                var text = CALayer()
                text.frame = grid
                text.masksToBounds = true
                text.addSublayer(face)
                text.filters = [inverse]
                for x in textGrow { text = advance(text, by: x) }
                text.filters = [inverse]
                for x in textTrim { text = advance(text, by: x) }
                text.filters = [inverse]
                for y: CGFloat in [-1, 2, -1] { text = advance(text, by: y, across: true) }
                seed.mask = text
                // Close only bounded gaps. A fixed pair of samples can
                // miss the paper above a title or land on another line.
                for y in lineGap { seed = advance(seed, by: y, across: true) }
                seed.filters = [inverse]
                for y in lineGap { seed = advance(seed, by: -y, across: true) }
                seed.filters = [inverse]
            }
            return seed
        }
        // Sample a pair of neighbours at equal distances. The middle
        // channel is the original value. The channels carry evidence
        // for the mask only and are never used to colour the page.
        func neighbours(x: CGFloat, y: CGFloat) -> NSObject? {
            guard let f = filter("chromaticAberration", ["inputRedOffset", "inputBlueOffset", "inputExtendEdges"])
            else { return nil }
            f.setValue(NSValue(point: CGPoint(x: x * unit, y: y * unit)), forKey: "inputRedOffset")
            f.setValue(NSValue(point: CGPoint(x: -x * unit, y: -y * unit)), forKey: "inputBlueOffset")
            f.setValue(true, forKey: "inputExtendEdges")
            return f
        }
        func interior(_ rows: CALayer) -> CALayer? {
            // A wide document may lose all row evidence through a dark photo.
            let sx = rows.bounds.width / padded.width
            let sy: CGFloat = 1 / photoStep
            // Keep one extra sampling interval for a page flush with
            // the right edge. Only the final result is clipped to the panel.
            let grid = CGRect(x: 0, y: 0, width: rows.bounds.width + 8 * unit,
                              height: ceil(padded.height * sy / unit) * unit)
            guard let down = resize(width: sx, height: sy),
                  let up = resize(width: 1, height: 1 / sy),
                  let dark = matrix(zeros + [0, 0, 0, -1000, 500], true)
            else { return nil }
            let sample = probe([paper, down, dark], 0.25)
            sample.frame = padded
            var seed = CALayer()
            seed.frame = grid
            seed.masksToBounds = true
            seed.addSublayer(sample)
            for x in widthProof { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            // Restore the sampled span, including a short allowance for
            // phase at both ends. Join adjacent samples as well so a
            // missed cell cannot leave a vertical stripe through a photo.
            // Native columns still clip the result.
            for x: CGFloat in [-8, -16, -32, -64, -16, 16, -1, 2] { seed = shifted(seed, in: grid, x: x, y: 0) }
            // Project from both ends in a taller working buffer. A fixed
            // empty border would discard photographs near the top or
            // bottom of the screen, especially on short displays.
            var span: CGFloat = 1
            while span * unit < grid.height + 6 * unit {
                let area = CGRect(x: 0, y: 0, width: grid.width, height: grid.height + 2 * span * unit)
                seed.frame = area
                seed = shifted(seed, in: area, x: 0, y: span)
                span *= 2
            }
            seed.filters = [half]
            seed = shifted(seed, in: grid, x: 0, y: 1 - span)
            seed.filters = [both, inverse]
            // Keep this coarse result strictly inside the document.
            // The original rows provide its precise outer edges.
            for y in photoTrim { seed = shifted(seed, in: grid, x: 0, y: y) }
            seed.filters = [inverse]
            let output = CALayer()
            output.frame = rows.bounds
            let wide = seed
            let combined = CALayer()
            combined.frame = rows.bounds
            combined.addSublayer(rows)
            combined.addSublayer(output)

            // The native row test deliberately rejects short runs, so it
            // loses the narrow white margins beside a dark photograph.
            // A thin rail has no parallel support seven cells away
            // on either side. Only such rails may bridge longer gaps.
            // A solid bright tile must not dim the dark tile beside it.
            guard let sparse = matrix(zeros + [0, 0, 0, -1000, 280], true),
                  let sides = neighbours(x: 7, y: 0),
                  let isolated = matrix(zeros + [-100, 100, -100, 0, -50], false) else { return nil }
            let margin = probe([paper, down, sparse], 0.25)
            margin.frame = padded
            seed = CALayer()
            seed.frame = grid
            seed.masksToBounds = true
            seed.addSublayer(margin)
            seed.filters = [inverse, gray, sides, isolated, inverse]
            for y in marginDepth { seed = shifted(seed, in: grid, x: 0, y: y) }
            seed.filters = [inverse]
            // Restore the vertical span only after the thin rails have
            // been distinguished from full-width page rows.
            for y: CGFloat in [-1, 2, -4, 3] { seed = shifted(seed, in: grid, x: 0, y: -y) }
            for x in marginGrow { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            for x in marginTrim { seed = shifted(seed, in: grid, x: x, y: 0) }
            // At a display edge there are no negative votes beyond the
            // screen. Reserve the last two cells for native evidence to
            // avoid projecting a partial sample into a one-pixel gap.
            let border = 2 * unit
            for y in [CGFloat.zero, grid.height - border] {
                let boundary = CALayer()
                boundary.frame = CGRect(x: 0, y: y, width: grid.width, height: border)
                boundary.backgroundColor = NSColor.black.cgColor
                seed.addSublayer(boundary)
            }
            seed.filters = [inverse]
            output.addSublayer(seed)

            // Limit photo support to rows with both a top and a bottom
            // sheet. The side edges below distinguish a photo from a gutter.
            let luma: [Float] = [0.21, 0.71, 0.08, 0, 0]
            guard let mono = matrix(luma + luma + luma + white, false),
                  let ends = neighbours(x: 0, y: contrastOffset),
                  let contrast = matrix(zeros + [100, -80, 100, 0, -138], false) else { return nil }
            let photo = probe([mono, ends, contrast, down, binary], 0.25)
            photo.frame = padded
            seed = CALayer()
            seed.frame = grid
            seed.masksToBounds = true
            seed.addSublayer(photo)
            // Open the contrast map before extending it vertically.
            // Otherwise a heading and a page can look like two paper
            // margins and cast a dark stripe across the gap between them.
            seed.filters = [inverse]
            for x in contrastWidth { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            for x in contrastWidth { seed = shifted(seed, in: grid, x: -x, y: 0) }
            // Recover the coarse cells lost by partial samples on both
            // sides. The side evidence and native columns clip the ends.
            for y: CGFloat in [-1, 2, -4, 3] { seed = shifted(seed, in: grid, x: 0, y: y) }
            for x: CGFloat in [-1, 2, -2, -1] { seed = shifted(seed, in: grid, x: x, y: 0) }
            // A horizontal change in either direction has a light side.
            // Look for two such edges enclosing the target. When the
            // background continues uninterrupted across the screen,
            // leave the gap between separate cards clear.
            guard let edge = neighbours(x: 32, y: 0),
                  let boundary = matrix(zeros + [-100, 200, -100, 0, -1.5], false),
                  let detect = matrix(zeros + [0, 0, 0, 100, -55], true) else { return nil }
            // Sample at 8 px vertically so a gap in a page edge
            // survives downsampling even between two bright cards.
            guard let wallDown = resize(width: sx, height: 1 / 8),
                  let wallUp = resize(width: 1, height: 8 * sy) else { return nil }
            var wallGrid = grid
            wallGrid.size.height = ceil(padded.height / 8)
            // Each mask needs a separate layer tree. Capture both
            // polarities so a photograph can be lighter or darker than
            // the desktop without losing the edge of the page.
            guard let opposite = matrix(zeros + [100, -200, 100, 0, -1.5], false) else { return nil }
            func sideEdges(inset: CGFloat, trim: [CGFloat]) -> CALayer {
                let input = CALayer()
                input.frame = wallGrid
                input.masksToBounds = true
                for polarity in [boundary, opposite] {
                    let line = probe([mono, edge, polarity, wallDown, detect], 0.25)
                    line.frame = padded
                    input.addSublayer(line)
                }
                var edges = input
                if inset > 0 {
                    let central = CALayer()
                    central.frame = wallGrid.insetBy(dx: inset * unit, dy: 0)
                    central.masksToBounds = true
                    input.frame.origin.x = -inset * unit
                    central.addSublayer(input)
                    edges = CALayer()
                    edges.frame = wallGrid
                    edges.addSublayer(central)
                }
                for y: CGFloat in [1, -1] { edges = shifted(edges, in: wallGrid, x: 0, y: y) }
                edges.filters = [inverse]
                for y in trim { edges = shifted(edges, in: wallGrid, x: 0, y: y) }
                edges.filters = [inverse]
                return edges
            }
            // Keep coarse contrast votes away from the top and bottom
            // of a meeting tile. The native row mask owns these edges.
            var walls = sideEdges(inset: 0, trim: [1, -2, 2, -2, 1])
            for x in marginGrow { walls = shifted(walls, in: wallGrid, x: x, y: 0) }
            walls.filters = [inverse]
            for x: CGFloat in [-1, 2, -4, 8, -16, 32, -50, 40] { walls = shifted(walls, in: wallGrid, x: x, y: 0) }
            walls.filters = [inverse]
            let rim = CALayer()
            rim.frame = grid
            rim.addSublayer(walls)
            rim.filters = [wallUp, binary]
            seed.mask = rim
            output.addSublayer(seed)

            // For broad paper, a single side is enough when the other
            // meets the display. Exclude peripheral controls and clipped
            // samples so they cannot turn an empty gutter into a photo.
            var spanEdges = sideEdges(inset: 12, trim: [1, -2, 1])
            // A neighbouring white window can share the same row.
            // Require a horizontal paper edge in the same column as
            // the side of the photograph. A continuous sidebar has none.
            guard let vertical = neighbours(x: 0, y: 8),
                  let transition = matrix(zeros + [-100, 200, -100, 0, -50], false) else { return nil }
            let surface = probe([paper, wallDown, binary, gray, vertical, transition], 0.25)
            surface.frame = padded
            var nearby = CALayer()
            nearby.frame = wallGrid
            nearby.masksToBounds = true
            nearby.addSublayer(surface)
            nearby.filters = [inverse]
            for y: CGFloat in [-1, 2, -1] { nearby = shifted(nearby, in: wallGrid, x: 0, y: y) }
            // Require enough continuous paper to rule out an unrelated
            // narrow window standing beside two separate documents.
            for x in contrastWidth { nearby = shifted(nearby, in: wallGrid, x: x, y: 0) }
            nearby.filters = [inverse]
            for x in contrastWidth { nearby = shifted(nearby, in: wallGrid, x: -x, y: 0) }
            // Reach a strip even when the opposite edge of an 840 px
            // photograph has scrolled offscreen (106 eight-pixel rows).
            for y: CGFloat in [-1, 2, -4, 8, -16, 32, -64, 64, -21] {
                nearby = shifted(nearby, in: wallGrid, x: 0, y: y)
            }
            spanEdges.mask = nearby
            for x: CGFloat in [-1, 2, -4, 8, -16, 32, -64, 128, -96, 96, -96] {
                spanEdges = shifted(spanEdges, in: wallGrid, x: x, y: 0)
            }
            let proof = CALayer()
            proof.frame = grid
            proof.addSublayer(spanEdges)
            proof.filters = [wallUp, binary]
            wide.mask = proof
            output.addSublayer(wide)
            // Expand all three kinds of interior support together.
            output.filters = [up, binary]
            return combined
        }
        func restore(_ seed: CALayer) -> CALayer? {
            guard let up = resize(width: padded.width / seed.bounds.width,
                                  height: padded.height / seed.bounds.height) else { return nil }
            // Clip before restoring the native extent, so the resize
            // filter can draw beyond the reduced input bounds.
            let output = CALayer()
            output.frame = padded
            output.addSublayer(seed)
            output.filters = [up, binary]
            return output
        }
        guard let horizontal = axis(horizontal: true),
              let vertical = axis(horizontal: false),
              let body = interior(horizontal),
              let rows = restore(body), let columns = restore(vertical) else { return nil }
        let coverage = CALayer()
        coverage.frame = rows.bounds
        coverage.addSublayer(rows)
        coverage.mask = columns
        coverage.frame.origin = CGPoint(x: -cell.width * unit, y: -cell.height * unit)
        live.frame = localBounds
        live.addSublayer(coverage)
        return live
    }
}
