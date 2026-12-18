import AppKit
import QuartzCore

/// Build a live coverage mask in the compositor. The app never receives
/// page pixels or reuses an outline from an earlier frame.
@MainActor
enum PageMask {
    // Require dense paper across three consecutive pixels. A thin
    // caption counts, but sparse text above a page must not extend it.
    static let rowDepth: [CGFloat] = [1, 1]
    static let columnDepth: [CGFloat] = [1, 1]
    // Cover a tall photograph, or a short isolated caption below it.
    // Rows determine the exact top and bottom. Limit their horizontal
    // reach so opposing meeting tiles cannot fill an empty middle tile.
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
    // A 37 px badge can touch the edge of a narrow page. Use the
    // smallest symmetric reach that still leaves a 40 px gutter open.
    static let lineGap: [CGFloat] = [1, -2, 4, -8, 14, -9]
    // Only the projected coordinate is compressed. Native edges and
    // cell offsets are specified in physical pixels at both scales.
    static let cell = CGSize(width: 16, height: 16)

    // The outer frame needs two independent spans. A large tile can
    // satisfy either test alone. Only their intersection may extend
    // across a moving dark shape that reaches the paper edge.
    // One narrow portrait (including partially sampled edges) cannot
    // justify carrying a slope through its antialiased top border.
    static let pageWidth: [CGFloat] = [1, 2, 4, 8, 16, 20]
    // A half-size sheet is only 800 pixels tall. Allow partial cells
    // without bridging the 720-pixel height of a meeting tile.
    static let pageHeight: [CGFloat] = [1, 2, 4, 8, 16, 15]
    // A badge or a grid of thumbnails can look like a short slope.
    // Require 35 consecutive cells, then restore the 34 lost cells
    // plus three at either end for the phase of the diagonal.
    static let turnDepth: [CGFloat] = [1, 2, 4, 8, 16, 3]
    static let turnRestore: [CGFloat] = [-1, 2, -4, -8, -16, -8, 1]
    // The edge must persist beyond the height of a 720 px meeting
    // tile. Do not extrapolate from a single tall edge into its neighbor.
    static let railLength: [CGFloat] = [-1, 2, -4, 8, -16, 32, -64, 128, -256, 128, -128]
    // Edge votes can already move sideways beneath a callout. Joining
    // across a 20 px vertical gap as well would turn four separate
    // slides around a participant into the sides of a single page.
    static let railGap: [CGFloat] = [1, -2, 4, -8, 3]
    static let railGrow: [CGFloat] = [-1, 2, -4, 8, -16, 14, -5]
    static let railTrim: [CGFloat] = [-1, 2, -4, 8, -16, 19, -12]
    static let railRestore: [CGFloat] = [-1, 2, -4, 8, -11, 5]
    static let pageSide: [CGFloat] = [1, 2, 4, 8, 16, 10]
    static let localReach: [CGFloat] = [-1, 2, -4, 8, -16, 21, -15, 32, -32]
    static let columnReach: [CGFloat] = [-1, 2, -4, 8, -16, 32, -64, 96, -31]

    // Bracket dark artwork from the two sides without following its
    // diagonal. Preserve the full sweep outside the display so that
    // clipping a partial interval cannot create a page.
    static let artworkReach: [CGFloat] = [1, 2, 4, 8, 16, 32, 64, 32]

    // A shorter continuous run is useful only when the two ends are
    // still paper on the row through the photograph. Otherwise a pair
    // of slides above and below a participant would darken their tile.
    static let frameProof: [CGFloat] = [1, 2, 4, 8, 16, 32, 6]
    // Bridge up to 640 px of photos on shorter pages. Larger gaps
    // include a 720 px participant with independent slides on all sides.
    static let frameGap: [CGFloat] = [1, -2, 4, -8, 5]
    // Check every cell so even a 40 px gutter breaks up a row of slides.
    // Overlap the range where narrow page edges stop covering a growing
    // photo. A 1,568 px page must already qualify as a broad sheet.
    // Carry one 16-cell step toward the leading edge. A one-way
    // sweep loses the left of a full-bleed photograph, while a
    // balanced sweep can accept a clipped 1,150 px meeting tile
    // at the right edge. Keep at least 1,280 px on the long side.
    static let widthProof: [CGFloat] = [1, 2, 4, 8, -16, 32, 34]
    // Allow the reverse step at the leading edge (81 - 16 = 65 cells)
    // to recover photos touching the display. With 16 cells to the
    // right, the first vote still spans more than a 1,280 px tile.
    static let widthStart = widthProof.reduce(0, +)
    static let widthEnd = widthProof.reduce(0) { $0 - min(0, $1) }
    static let photoTrim: [CGFloat] = [1, -2, 1]
    // Evidence for thin vertical paper margins has to persist along a
    // column. Isolated headings and controls are not enough to join tiles.
    static let marginDepth: [CGFloat] = [-1, 2, -3, 2]
    static let marginGrow: [CGFloat] = [-1, 2, -4, 8, -16, 32, -64, 32]
    static let marginTrim: [CGFloat] = [-1, 2, -4, 8, -16, 32, -64, 45, -10]
    static let marginRestore: [CGFloat] = [-1, 2, -4, 8, -13, 13]
    static let marginPadding: CGFloat = 100
    static let contrastOffset: CGFloat = 320
    // A 600 px meeting tile or a detached heading cannot establish
    // support for a photograph. A 700 px document still can.
    static let contrastWidth: [CGFloat] = [1, 2, 4, 8, 16, 9]
    // A photo may keep 256 px of paper on each side when its upper
    // edge is scrolled away. Do not treat a full 600 px tile as a rail.
    static let marginSample: CGFloat = 288
    static let photoStep: CGFloat = 32

    static func make(bounds localBounds: CGRect, scale: CGFloat, paper: NSObject,
                     filter: (String, [String]) -> NSObject?,
                     matrix: ([Float], Bool) -> NSObject?,
                     probe: ([NSObject], Double) -> CALayer) -> CALayer? {
        let live = CALayer()
        let white: [Float] = [0, 0, 0, 0, 1]
        let zeros = [Float](repeating: 0, count: 15)
        let alpha: [Float] = [0, 0, 0, 1, 0]
        guard let bright = matrix(zeros + [210, 710, 80, 0, -657], false),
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
        // Rows need high occupancy to reject text outside the document.
        guard let binary = matrix(zeros + [0, 0, 0, 1000, -500], true),
              let rowInk = matrix(zeros + [-1000, 0, 0, 0, 740], true),
              // A single pixel of paper can remain in a 16 px cell.
              // In the half-cell sample, 7.5% separates that edge from
              // the Lanczos fringe of the neighbouring meeting tile.
              let localInk = matrix(zeros + [-1000, 0, 0, 0, 75], true) else { return nil }
        // Keep a guard cell around the mask so the phase shift can
        // recover the first pixels without copying a neighbouring vote.
        let unit = 1 / scale
        let padded = CGRect(x: 0, y: 0, width: localBounds.width + 2 * cell.width * unit,
                            height: localBounds.height + 2 * cell.height * unit)
        // The native row, column and margin tests must share the same
        // display origin, even when only a small area was redrawn. A
        // one-pixel shift here exposes an entire white edge. Keep the
        // padded working area off the shared backdrop itself.
        let source = probe([], 1)
        guard source.responds(to: NSSelectorFromString("setCaptureOnly:")) else { return nil }
        let nativeGroup = UUID().uuidString
        source.setValue(true, forKey: "captureOnly")
        source.setValue(nativeGroup, forKey: "groupName")
        source.frame = localBounds
        live.addSublayer(source)
        func nativeProbe(_ filters: [NSObject]) -> CALayer {
            let sample = probe(filters, 1)
            sample.setValue(nativeGroup, forKey: "groupName")
            return sample
        }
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

        // Positive cells mark a persistent change in the position of a
        // paper edge. A straight tile edge only responds at its corners.
        // Each axis needs its own layer tree to avoid reparenting a mask.
        func turns(in panel: CGRect) -> CALayer? {
            // Measure the change over 192 px to distinguish near-vertical
            // motion from a straight divider in a meeting.
            guard let coarse = resize(width: 1 / cell.width, height: 1 / cell.height),
                  let across = neighbours(x: 1, y: 0),
                  let along = neighbours(x: 0, y: 12),
                  let turn = matrix(zeros + [-100, 200, -100, 0, -50], false),
                  let isolated = matrix(zeros + [-100, 100, -100, 0, -50], false) else { return nil }
            let votes = probe([paper, coarse, binary, gray, across, turn, gray, along, isolated], 0.25)
            votes.frame = padded
            var core = CALayer()
            core.frame = panel
            core.masksToBounds = true
            core.addSublayer(votes)
            for x: CGFloat in [-1, 2, -4, 8, -5] { core = shifted(core, in: panel, x: x, y: 0) }
            core.filters = [inverse]
            for y in turnDepth {
                core = shifted(core, in: panel, x: 0, y: y)
            }
            core.filters = [inverse]
            for y in turnRestore {
                core = shifted(core, in: panel, x: 0, y: y)
            }
            return core
        }

        // Local evidence qualifies the sheet, never the final tint. Project
        // across the artwork in cells, then intersect the two long native
        // spans. Growing the coverage along a slope leaves a staircase.
        func sheetArea(horizontal: Bool, grid: CGRect) -> CALayer? {
            let panel = CGRect(x: 0, y: 0, width: padded.width / cell.width, height: padded.height / cell.height)
            guard var core = turns(in: panel),
                  let grow = resize(width: grid.width / panel.width, height: grid.height / panel.height) else { return nil }
            for x: CGFloat in [1, -2, 4, -8, 16, -32, 64, -128, 64, -64] {
                core = shifted(core, in: panel, x: x, y: 0)
            }
            for y: CGFloat in [1, -2, 4, -8, 16, -32, 64, -112, 60] {
                core = shifted(core, in: panel, x: 0, y: y)
            }
            if !horizontal {
                guard let reduceGray = resize(width: 1 / cell.width, height: 1 / cell.height) else { return nil }
                // Two documents may each contain diagonal artwork. A sustained
                // strip of paper on both sides of a straight gap separates them.
                // Check this only for inferred columns. Direct paper always wins.
                guard let near = neighbours(x: 2, y: 0),
                      let left = matrix(zeros + [100, -100, 0, 0, -50], false),
                      let right = matrix(zeros + [0, -100, 100, 0, -50], false) else { return nil }
                func wall(_ polarity: NSObject, direction: CGFloat) -> CALayer {
                    let sensor = probe([paper, reduceGray, binary, gray, near, polarity], 0.25)
                    sensor.frame = padded
                    var edge = CALayer()
                    edge.frame = panel
                    edge.masksToBounds = true
                    edge.addSublayer(sensor)
                    edge.filters = [inverse]
                    for step: CGFloat in [1, 2, 4, 8, 16] { edge = shifted(edge, in: panel, x: 0, y: step) }
                    edge.filters = [inverse]
                    var step: CGFloat = 1
                    while step * unit < panel.width {
                        edge = shifted(edge, in: panel, x: step * direction, y: 0)
                        step *= 2
                    }
                    return edge
                }
                var divider = wall(left, direction: 1)
                divider.mask = wall(right, direction: -1)
                for step in columnReach { divider = shifted(divider, in: panel, x: 0, y: step) }
                for x: CGFloat in [-1, 2, -1] { divider = shifted(divider, in: panel, x: x, y: 0) }
                divider.filters = [inverse]
                core.mask = divider
            }
            let result = CALayer()
            result.frame = grid
            result.addSublayer(core)
            result.filters = [grow, binary]
            return result
        }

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
            // At uniform luminance L the response is 4L - 2.16. Only
            // paper above 0.665 crosses the 0.5 vote, keeping a flat gray
            // desktop outside the sheet even while a diagonal is moving.
            // A dark graphic still contributes votes at both boundaries.
            // Reduce only the projection axis before doing the color math.
            let luma: [Float] = [0.21, 0.71, 0.08, 0, 0]
            guard let region = sheetArea(horizontal: horizontal, grid: grid),
                  let mono = matrix(luma + luma + luma + white, false),
                  let side = neighbours(x: horizontal ? 2 : 0, y: horizontal ? 0 : 2),
                  let change = matrix(zeros + [-180, 364, -180, 0, -2.16], false),
                  let vote = matrix(zeros + [100, 0, 0, 0, -50], false) else { return nil }
            func withSheet(_ input: CALayer) -> CALayer {
                let ink = nativeProbe([down, mono, side, change, gray, align, vote])
                ink.frame = padded
                var span = CALayer()
                span.frame = grid
                span.masksToBounds = true
                span.addSublayer(ink)
                // Ignore the halo from the padded sample. A false edge at
                // the top and bottom would qualify every column.
                let valid = CALayer()
                valid.frame = grid.insetBy(dx: horizontal ? 5 * unit : 0, dy: horizontal ? 0 : 5 * unit)
                valid.backgroundColor = NSColor.black.cgColor
                span.mask = valid

                // Close only intervals bracketed by evidence on this axis.
                // Keep the negative result for the minimum-width test.
                let padding = artworkReach.reduce(0, +) * unit
                var area = grid
                if horizontal { area.size.width += padding }
                else { area.size.height += padding }
                func extend(_ layer: CALayer, by step: CGFloat) -> CALayer {
                    shifted(layer, in: area, x: horizontal ? step : 0, y: horizontal ? 0 : step)
                }
                for step in artworkReach { span = extend(span, by: step) }
                span.filters = [inverse]
                for step in artworkReach { span = extend(span, by: -step) }
                let length = horizontal ? pageWidth : pageHeight
                for step in length { span = advance(span, by: step) }
                for step in rowDepth { span = advance(span, by: step, across: true) }
                span.filters = [inverse]
                for step in rowDepth { span = advance(span, by: -step, across: true) }
                for step in length { span = advance(span, by: -step) }
                // The leading row may lose half a cell to resampling and
                // another cell to the direction of contrast. The native
                // orthogonal edge clips this allowance before display.
                let output = CALayer()
                output.frame = grid
                output.addSublayer(input)
                let reach: CGFloat = horizontal ? 1 : 2
                span = advance(span, by: -reach)
                span = advance(span, by: reach)
                span.mask = region
                output.addSublayer(span)
                return output
            }
            let sample: CALayer
            if horizontal {
                // Both axes require actual paper so a gray participant
                // between four slides cannot become a document. Only a
                // confirmed sloping side accepts the darker material.
                sample = nativeProbe([bright, down, gray, align, rowInk])
            } else {
                // Require brighter pixels to keep gray sidebars out. The
                // lower column occupancy still admits paper under text.
                guard let ink = matrix(zeros + [-1000, 0, 0, 0, 340], true) else { return nil }
                sample = nativeProbe([bright, down, gray, align, ink])
            }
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
            for step in horizontal ? rowGrow : columnReach { seed = advance(seed, by: step) }
            seed.filters = [inverse]
            for step in horizontal ? rowTrim : trim { seed = advance(seed, by: step) }
            if horizontal {
                seed.filters = [inverse]
                // The density test rejects bright headings outside a page.
                // A second, less strict pass requires local paper even on
                // the last line, where there is no lower margin to sample.
                // Centre that vote between cells to keep the last partial
                // cell without spreading both edges into a narrow gutter.
                guard let alignText = filter("chromaticAberration", ["inputRedOffset", "inputExtendEdges"]) else { return nil }
                alignText.setValue(NSValue(point: CGPoint(x: 0.5 / scale, y: phase)), forKey: "inputRedOffset")
                alignText.setValue(true, forKey: "inputExtendEdges")
                let face = nativeProbe([bright, down, gray, alignText, localInk])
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
                // The sweep reaches beyond the 16 px sampling border.
                // Clip only after both directions to keep the last rows
                // clear when the page ends just above the display edge.
                let marginHeight = 4 * unit
                var extended = grid
                extended.size.height += 2 * marginHeight
                let bounded = CALayer()
                bounded.frame = extended
                seed.frame.origin.y = marginHeight
                bounded.addSublayer(seed)
                seed = bounded
                for y in lineGap { seed = shifted(seed, in: extended, x: 0, y: y) }
                seed.filters = [inverse]
                for y in lineGap { seed = shifted(seed, in: extended, x: 0, y: -y) }
                seed.filters = [inverse]
                seed.frame.origin.y = -marginHeight

                let union = CALayer()
                union.frame = grid
                // A narrow feed can have just 16 px of paper beside a photo.
                // Keep the native row coordinate and accept partial cells.
                // Weight red more here so warm callouts crossing a margin
                // can carry the edge without admitting a neutral gray tile.
                guard let edgeInk = matrix(zeros + [-1000, 0, 0, 0, 225], true),
                      let margin = matrix(zeros + [360, 590, 50, 0, -657], false) else { return nil }

                // Score each side independently. A photo highlight may touch
                // a rail, but two wide slides facing one another are not a
                // single page. Green keeps the center vote. Red and blue
                // carry votes 4 cells away. Require two more votes at
                // 288 and 896 px on the same side of the edge.
                // Check within the margin of a photo-bearing slide.
                // The intermediate sample prevents a third window beyond
                // the photo from being mistaken for continuous paper.
                // Premultiplication gives a missing near vote zero weight
                // even when a separate page occupies the distant sample.
                // Each side costs 0 (empty), 0.5 (near) or 1 (all three).
                // Accept a lit center with at most one near-only neighbor.
                guard let midway = neighbours(x: 14, y: 0),
                      let distant = neighbours(x: 38, y: 0),
                      let connected = matrix([1, 0, 0, 0, 0,
                                              0, 0, 0, 0, 1,
                                              0, 0, 1, 0, 0,
                                              0, 1, 0, 0, 0], false),
                      let reach = matrix([0.5, 0, 0, 0, 0.5,
                                          0, 0, 0, 0, 1,
                                          0, 0, 0.5, 0, 0.5,
                                          0, 1, 0, 0, 0], false),
                      let opaque = matrix([1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0] + white, true),
                      let adjacent = neighbours(x: 4, y: 0),
                      let border = matrix(zeros + [-100, 100, -100, 0, -25], false) else { return nil }
                let edge = nativeProbe([margin, down, gray, align, edgeInk])
                edge.frame = padded
                var pair = CALayer()
                pair.frame = grid
                pair.masksToBounds = true
                pair.addSublayer(edge)
                // Reject isolated headings first, bridge short interruptions
                // in a rail, then require a long continuous run. Otherwise
                // text above the page would extend its top into the desktop.
                let edgeDepth: [CGFloat] = [-1, 2, -4, 8, -16]
                for y in edgeDepth { pair = advance(pair, by: y, across: true) }
                pair.filters = [inverse]
                for y in edgeDepth { pair = advance(pair, by: -y, across: true) }
                // Let the edge move two cells under a callout before
                // checking continuity. Only native columns set the width.
                for x: CGFloat in [1, -2, 1] { pair = advance(pair, by: x) }
                for y in railGap { pair = advance(pair, by: y, across: true) }
                pair.filters = [inverse]
                for y in railGap { pair = advance(pair, by: -y, across: true) }
                for y in railLength { pair = advance(pair, by: y, across: true) }
                pair.filters = [inverse, gray, distant, connected, opaque,
                                midway, reach, opaque, adjacent, border]
                // Join rails up to 50 cells apart. Trimming another 12
                // cells removes single edges, including those of tall
                // meeting tiles. Restore that width plus the allowance
                // for a label crossing the edge in a single sweep.
                for x in railGrow { pair = advance(pair, by: x) }
                pair.filters = [inverse]
                for x in railTrim { pair = advance(pair, by: -x) }
                pair.filters = [inverse]
                for y in railLength { pair = advance(pair, by: -y, across: true) }
                for x in railRestore { pair = advance(pair, by: x) }
                union.addSublayer(pair)
                union.addSublayer(seed)
                guard let filled = interior(union) else { return nil }
                return withSheet(filled)
            }

            for x in pageSide { seed = advance(seed, by: x, across: true) }
            seed.filters = [inverse]
            for x in pageSide { seed = advance(seed, by: -x, across: true) }
            guard let clipped = clipColumns(seed, in: grid) else { return nil }
            return withSheet(clipped)
        }

        // Keep a long column vote local to its page. The independent
        // artwork pass supplies columns with no direct paper.
        func clipColumns(_ seed: CALayer, in grid: CGRect) -> CALayer? {
            let panel = CGRect(x: 0, y: 0, width: grid.width / cell.width, height: grid.height)
            // Keep the long native projection local. Otherwise a white
            // sheet below a grey window would dim both along the same column.
            // Half-scale samples keep a three-pixel caption visible. Use
            // eight-pixel horizontal cells so the edge vote cannot jump
            // across the gutter to an adjacent gray participant.
            guard let coarse = resize(width: 2 / cell.width, height: 2 / cell.height),
                  let expand = resize(width: cell.width / 2, height: 0.5),
                  let present = matrix(zeros + [0, 0, 0, 1000, -50], true) else { return nil }
            let source = probe([paper, coarse, present], 0.5)
            source.frame = padded
            var local = CALayer()
            // Close only vertical gaps with paper at both ends. A one-sided
            // reach would dim a separate participant below a white slide.
            // Preserve the entire sweep (-68 ... +63 cells) at display edges.
            var paddedPanel = panel
            paddedPanel.size.width = 2 * panel.width + 160 * unit
            paddedPanel.size.height = panel.height * 2 + 136 * unit
            source.frame.origin.y = 72 * unit
            local.frame = paddedPanel
            local.masksToBounds = true
            local.addSublayer(source)
            for step in localReach { local = shifted(local, in: paddedPanel, x: 0, y: step) }
            local.filters = [inverse]
            for step in localReach { local = shifted(local, in: paddedPanel, x: 0, y: -step) }
            local.filters = [inverse]
            // A photo can scroll out at one end. Only narrow, isolated
            // margins can bridge it. Broad meeting tiles also flank a
            // gap but should leave the participant in the middle alone.
            guard let sides = neighbours(x: marginSample * 2 / cell.width, y: 0),
                  let isolated = matrix(zeros + [-100, 100, -100, 0, -50], false) else { return nil }
            let rails = probe([paper, coarse, binary], 0.25)
            rails.frame = source.frame
            var paired = CALayer()
            paired.frame = paddedPanel
            paired.masksToBounds = true
            paired.addSublayer(rails)
            paired.filters = [gray, sides, isolated]
            // Close up to 1,152 px at the eight-pixel pitch.
            let across: [CGFloat] = [1, 2, 4, 8, 16, 32, 64, 17]
            for step in across { paired = shifted(paired, in: paddedPanel, x: step, y: 0) }
            paired.filters = [inverse]
            for step in across { paired = shifted(paired, in: paddedPanel, x: -step, y: 0) }
            paired.filters = [inverse]
            // A caption overlay can hide the ends of both white margins.
            // This allowance only permits existing native columns. The row
            // test still owns the exact first and last pixels of the feed.
            for y: CGFloat in [1, -2, 4, -8, 8, -3] { paired = shifted(paired, in: paddedPanel, x: 0, y: y) }
            let combined = CALayer()
            combined.frame = paddedPanel
            combined.addSublayer(paired)
            combined.addSublayer(local)
            local = combined
            // Account for partial cells and the phase of the two resizes.
            // Recover the leading row in every alignment while avoiding
            // the next tile across a 40 px horizontal gutter.
            for step: CGFloat in [-1, -1, 2] { local = shifted(local, in: paddedPanel, x: step, y: 0) }
            for step: CGFloat in [-1, 3, -1] { local = shifted(local, in: paddedPanel, x: 0, y: step) }
            local.frame.origin.y = -72 * unit
            let votes = CALayer()
            votes.frame = grid
            votes.addSublayer(local)
            votes.filters = [expand, binary]
            seed.mask = votes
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
            func paperGrid(_ threshold: NSObject) -> CALayer {
                let sample = probe([paper, down, threshold], 0.25)
                sample.frame = padded
                let layer = CALayer()
                layer.frame = grid
                layer.masksToBounds = true
                layer.addSublayer(sample)
                return layer
            }
            func project(_ source: CALayer) -> CALayer {
                var seed = source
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
                return seed
            }
            // A full-width photo can have no side margins at all. Reserve
            // this fallback for broad sheets with separate edge evidence.
            var seed = paperGrid(dark)
            for x in widthProof { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            // Clipping intermediate shadows can make short rows look
            // continuous at a display edge. Reject those votes before
            // projecting across a gap between stacked meeting tiles.
            let supported = CALayer()
            supported.frame = CGRect(x: widthStart * unit, y: 0,
                                     width: max(0, grid.width - (widthStart + widthEnd) * unit),
                                     height: grid.height)
            supported.backgroundColor = NSColor.black.cgColor
            seed.mask = supported
            for x in widthProof { seed = shifted(seed, in: grid, x: -x, y: 0) }
            // Recover a partial cell plus the resampling phase. Both
            // ends stay within the 40 px gap between meeting tiles.
            for x: CGFloat in [-1, 2, -1] { seed = shifted(seed, in: grid, x: x, y: 0) }
            let complete = project(seed)

            // A full-bleed chart may leave no paper along either side.
            // On narrower sheets bridge only a bounded gap (12 x 32 px)
            // between two long rows. Trim before restoring the width,
            // since coarse samples must never define the outer edge.
            seed = paperGrid(dark)
            for x in pageWidth { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            let gap: [CGFloat] = [1, -2, 4, -4, 1]
            for y in gap { seed = shifted(seed, in: grid, x: 0, y: y) }
            seed.filters = [inverse]
            for y in gap + photoTrim { seed = shifted(seed, in: grid, x: 0, y: -y) }
            seed.filters = [inverse]
            for x in pageWidth { seed = shifted(seed, in: grid, x: -x, y: 0) }
            for x: CGFloat in [-1, 1] { seed = shifted(seed, in: grid, x: x, y: 0) }
            let chart = seed
            // For a smaller page, find a continuous horizontal run above
            // and below the same interval. Check its two ends on the
            // current row before restoring its width. This keeps slides
            // above and below a dark participant from filling the gap.
            seed = paperGrid(dark)
            for x in frameProof { seed = shifted(seed, in: grid, x: x, y: 0) }
            seed.filters = [inverse]
            for y in frameGap { seed = shifted(seed, in: grid, x: 0, y: y) }
            seed.filters = [inverse]
            for y in frameGap { seed = shifted(seed, in: grid, x: 0, y: -y) }
            seed.filters = [inverse]
            var endsOfFrame = shifted(paperGrid(dark), in: grid, x: frameProof.reduce(0, +), y: 0)
            // Ignore partial rows next to a gutter before upsampling.
            for y in photoTrim { endsOfFrame = shifted(endsOfFrame, in: grid, x: 0, y: y) }
            endsOfFrame.filters = [inverse]
            seed.mask = endsOfFrame
            for x in frameProof { seed = shifted(seed, in: grid, x: -x, y: 0) }
            let output = CALayer()
            output.frame = rows.bounds
            output.addSublayer(seed)
            let combined = CALayer()
            combined.frame = rows.bounds
            combined.addSublayer(rows)
            combined.addSublayer(output)

            // The native row test deliberately rejects short runs, so it
            // loses the narrow white margins beside a dark photograph.
            // Require dark neighbours on both sides of a rail.
            // On this coarse pass, sample 160 px either way. A 256 px
            // margin can still qualify near its center, but a 368 px
            // strip beside a slide photo cannot bridge to another tile.
            guard let sparse = matrix(zeros + [0, 0, 0, -1000, 280], true),
                  let sides = neighbours(x: 160 / cell.width, y: 0),
                  let isolated = matrix(zeros + [-100, 100, -100, 0, -50], false) else { return nil }
            seed = paperGrid(sparse)
            seed.filters = [inverse, gray, sides, isolated, inverse]
            for y in marginDepth { seed = shifted(seed, in: grid, x: 0, y: y) }
            seed.filters = [inverse]
            // Restore the vertical span only after the thin rails have
            // been distinguished from full-width page rows.
            for y: CGFloat in [-1, 2, -4, 3] { seed = shifted(seed, in: grid, x: 0, y: -y) }
            // A lone sliver along a sloping image is not a pair of
            // margins. Trim more than we grew, then restore survivors.
            // Reserve space on both sides so clipping cannot preserve
            // the sliver near the left or right display edge.
            var canvas = grid
            canvas.size.width += 2 * marginPadding * unit
            seed.frame.origin.x = marginPadding * unit
            for x in marginGrow { seed = shifted(seed, in: canvas, x: x, y: 0) }
            seed.filters = [inverse]
            for x in marginTrim { seed = shifted(seed, in: canvas, x: x, y: 0) }
            seed.filters = [inverse]
            for x in marginRestore { seed = shifted(seed, in: canvas, x: x, y: 0) }
            seed.filters = [inverse]
            seed.frame.origin.x = -marginPadding * unit
            let clipped = CALayer()
            clipped.frame = grid
            clipped.masksToBounds = true
            clipped.addSublayer(seed)
            seed = clipped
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
            // Even a black gutter with white on one side and a gray tile
            // (luma <= 0.657) on the other scores below 168. White on
            // both sides still supports a photo below about 0.8 luminance.
            let luma: [Float] = [0.21, 0.71, 0.08, 0, 0]
            guard let mono = matrix(luma + luma + luma + white, false),
                  let ends = neighbours(x: 0, y: contrastOffset),
                  let contrast = matrix(zeros + [100, -40, 100, 0, -168], false) else { return nil }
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
            // A 16 px margin can straddle two cells. At the leading
            // edge the contrast sample can lose one more partial cell.
            // The rim and native columns still constrain this support
            // so it cannot set the final edge across a meeting gutter.
            for y: CGFloat in [-1, 2, -4, 3] { seed = shifted(seed, in: grid, x: 0, y: y) }
            for x: CGFloat in [-1, 2, -2] { seed = shifted(seed, in: grid, x: x, y: 0) }
            // A photo can be lighter or darker than the desktop. Carry
            // the two edge votes in red and green through one reduction.
            // Threshold each separately so opposite edges in a textured
            // cell cannot add up to a false wall between meeting tiles.
            guard let edge = neighbours(x: 32, y: 0),
                  let sides = matrix([-100, 200, -100, 0, -1.5,
                                       100, -200, 100, 0, -1.5,
                                       0, 0, 0, 0, 0] + white, false),
                  let detect = matrix([100, 0, 0, 0, -55,
                                       0, 100, 0, 0, -55,
                                       0, 0, 0, 0, 0] + white, true),
                  // Preserve source-over for fractional votes too. Store
                  // R * (1 - G) in premultiplied red and 1 - G in alpha.
                  let weight = matrix([1, 0, 0, 0, 0,
                                       0, 0, 0, 0, 0,
                                       0, 0, 0, 0, 0,
                                       0, -1, 0, 0, 1], false),
                  let union = matrix(zeros + [1, 0, 0, -1, 1], true) else { return nil }
            // Sample at 8 px vertically so a gap in a page edge
            // survives downsampling even between two bright cards.
            guard let wallDown = resize(width: sx, height: 1 / 8),
                  let wallUp = resize(width: 1, height: 8 * sy) else { return nil }
            var wallGrid = grid
            wallGrid.size.height = ceil(padded.height / 8)
            func sideEdges(inset: CGFloat, trim: [CGFloat]) -> CALayer {
                let input = CALayer()
                input.frame = wallGrid
                input.masksToBounds = true
                let line = probe([mono, edge, sides, wallDown, detect, weight, union], 0.25)
                line.frame = padded
                input.addSublayer(line)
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
            complete.mask = proof
            output.addSublayer(chart)
            // Only the short bridge needs the native gutter test.
            output.filters = [up, binary]
            // A continuous horizontal gutter can be shorter than a line
            // of text. Look along each native row for either light material
            // or a horizontal change of luminance at a document edge.
            // Compare cells two apart to avoid interpreting alternating
            // samples on a flat gray desktop as a boundary. A flat row
            // needs 2L - 0.84 > 0.5, while a faint edge on a dark chart
            // still contributes contrast. Extend the joined interval
            // by the sampling radius to recover a partially covered
            // last cell without pulling in the next gutter.
            let reach: CGFloat = 2
            guard let row = resize(width: sx, height: 1),
                  let offset = neighbours(x: reach, y: 0),
                  let sharp = matrix(zeros + [-200, 402, -200, 0, -0.84], false),
                  let move = neighbours(x: 0, y: 2),
                  let channel = matrix(zeros + [100, 0, 0, 0, -50], false) else { return nil }
            let support = nativeProbe([row, mono, offset, sharp, gray, move, channel])
            support.frame = padded
            var evidence = CALayer()
            evidence.frame = rows.bounds
            evidence.masksToBounds = true
            evidence.addSublayer(support)
            var area = rows.bounds
            // Cover the 1,496 px photo between two 20 px margins
            // without joining edges across a 1,600 px meeting canvas.
            // The first six steps span 63 cells at 16 px per cell.
            let bridge: CGFloat = 94
            let last = bridge - 63
            area.size.width += bridge * unit
            for x: CGFloat in [1, 2, 4, 8, 16, 32, last] {
                evidence = shifted(evidence, in: area, x: x, y: 0)
            }
            evidence.filters = [inverse]
            for x: CGFloat in [1, 2, 4, 8, 16, 32, last - 2 * reach] {
                evidence = shifted(evidence, in: area, x: -x, y: 0)
            }
            evidence.filters = [inverse]
            evidence.frame.origin.x = -reach * unit
            combined.mask = evidence
            // Confirmed broad photos have independent side and width
            // evidence. Never cut them with the short row test above.
            let allRows = CALayer()
            allRows.frame = rows.bounds
            allRows.addSublayer(combined)
            let longer = CALayer()
            longer.frame = rows.bounds
            longer.addSublayer(complete)
            longer.filters = [up, binary]
            allRows.addSublayer(longer)
            return allRows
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
              let rows = restore(horizontal), let columns = restore(vertical) else { return nil }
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
