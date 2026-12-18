import Foundation
import SwiftUI

@main
enum CoverageTests {
    @MainActor
    static func checkBrightness() {
        var strength = 15
        let control = BrightnessSlider(title: "テスト", strength: Binding(
            get: { strength }, set: { strength = $0 }))
        precondition(control.brightness == 85)
        for value in 30...100 {
            control.brightness = Double(value)
            precondition(strength == 100 - value && control.brightness == Double(value))
        }
    }

    @MainActor
    static func checkSettings() {
        let suite = "KageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // A brightness saved by an older installation must survive migration.
        defaults.set(50, forKey: "strength")
        let session = Session(defaults: defaults)
        precondition(session.threshold.percent == 10 && session.strength == 50)
        precondition(session.focusEnabled)
        session.focusEnabled = false
        session.threshold = AreaThreshold(25)
        let restored = Session(defaults: defaults)
        precondition(restored.threshold.percent == 25 && restored.strength == 50)
        precondition(!restored.focusEnabled)
        restored.focusEnabled = true
        restored.strength = 0
        restored.threshold = AreaThreshold(5)
        let original = Session(defaults: defaults)
        precondition(original.focusEnabled)
        precondition(original.threshold.percent == 5 && original.strength == 0)
    }

    static func checkArea() {
        precondition(AreaThreshold(Int.min).percent == 5 && AreaThreshold(Int.max).percent == 95)
        var previous: Float = 0
        for percent in AreaThreshold.range {
            let threshold = AreaThreshold(percent)
            let enter = threshold.cutoff(active: false) - threshold.offset
            let hold = threshold.cutoff(active: true) - threshold.offset
            precondition(enter > previous && enter < AreaThreshold.vote)
            precondition(abs((enter - hold) / AreaThreshold.vote - 0.02) < 0.001)
            previous = enter
            precondition(threshold.releasePercent == percent - 2)
            var active = false
            for (delta, expected) in [(-1, false), (0, true), (-1, true), (-2, true), (-3, false)] {
                let bin = (Double(percent + delta) / 2 + Double(threshold.offset) * 64).rounded()
                active = threshold.shouldHold(luma: bin / 64, active: active)
                precondition(active == expected)
            }
        }
    }

    @MainActor
    static func checkFocus(scale: CGFloat) {
        // Each shadow contributes its input and a displaced copy. Every
        // offset between the limits must be present to reject a one-line gap.
        func footprint(_ steps: [CGFloat]) -> Set<Int> {
            var values: Set<Int> = [0]
            for step in steps {
                values.formUnion(values.map { $0 + Int(step) })
            }
            precondition(values == Set(values.min()!...values.max()!))
            return values
        }
        precondition(footprint(PageMask.rowDepth) == Set(0...2))
        // A short turn at a corner must not count as a moving side.
        // Restore the entire detected run with minimal overhang at both ends.
        let art = footprint(PageMask.artworkReach)
        precondition(art.min() == 0 && CGFloat(art.max()!) * PageMask.cell.width >= 2400)
        let depth = footprint(PageMask.turnDepth)
        let sweep = footprint(PageMask.turnRestore)
        precondition(depth.count > 10 && sweep.max() == 3 && sweep.min() == -depth.count - 2)

        // A single edge (four cells of contrast) must disappear. Two
        // margins can support a phone page, but not a 960 px meeting slot.
        let railSpan = footprint(PageMask.railGrow).count - 1
        let removed = footprint(PageMask.railTrim).count - 1 - railSpan
        precondition(removed >= 4 && footprint(PageMask.railRestore).count > removed)
        precondition(footprint(PageMask.railLength).count > 720)
        // A half-size meeting still has a 20 px gap between rows.
        precondition(footprint(PageMask.railGap).count - 1 < 20)
        precondition(CGFloat(railSpan) * PageMask.cell.width >= 782)
        precondition(CGFloat(railSpan + 8) * PageMask.cell.width < 960)
        precondition(CGFloat(footprint(PageMask.pageWidth).count) * PageMask.cell.width > 814)
        let sheetHeight = CGFloat(footprint(PageMask.pageHeight).count) * PageMask.cell.height
        precondition(sheetHeight > 720 && sheetHeight < 800)
        let outline = footprint(PageMask.columnReach)
        precondition(outline.contains(-100) && outline.contains(100))
        let margins = footprint(PageMask.marginDepth)
        precondition(margins == Set(-4...4))
        precondition(CGFloat(margins.count) * PageMask.photoStep > 240)
        let reach = footprint(PageMask.marginGrow)
        let retreat = footprint(PageMask.marginTrim)
        // A pair of rails must meet even just below the wide-photo
        // threshold, and the resulting fill must retain both rails.
        let samples = footprint(PageMask.widthProof)
        // The negative step recovers the leading edge. Keep enough
        // positive reach to reject a meeting tile at the opposite edge.
        // Starting beyond the net reach lost the first 128 px of a photo.
        precondition(samples.min()! <= -16)
        precondition(PageMask.widthStart == CGFloat(samples.max()! + samples.min()!))
        precondition(PageMask.widthEnd == CGFloat(-samples.min()!))
        precondition((PageMask.widthStart + PageMask.widthEnd) * PageMask.cell.width > 1280)
        let extentInCells = samples.max()! - samples.min()!
        let distance = extentInCells - 1
        let rails = Set([0, distance])
        let extended = Set(rails.flatMap { x in reach.map { x + $0 } })
        precondition(retreat.allSatisfy { abs($0) <= Int(PageMask.marginPadding) })
        let restore = footprint(PageMask.marginRestore)
        func bridge(_ pixels: Set<Int>) -> Set<Int> {
            let core = pixels.filter { x in retreat.allSatisfy { pixels.contains(x - $0) } }
            return Set(core.flatMap { x in restore.map { x + $0 } })
        }
        precondition(bridge(reach).isEmpty)
        precondition(Set(0...distance).isSubset(of: bridge(extended)))
        precondition(PageMask.contrastOffset > 120)
        let band = footprint(PageMask.contrastWidth)
        let extent = CGFloat(band.count) * PageMask.cell.width
        // The false bridge from a heading reached 176 px. Narrow
        // pages with a full-width photograph must still be supported.
        precondition(extent > 600 && extent < 700)
        let separatedMarks = Set(0..<26).union(28..<54)
        precondition(!separatedMarks.contains { x in band.allSatisfy { separatedMarks.contains(x - $0) } })
        let vertical = footprint(PageMask.columnDepth)
        let spread = footprint(PageMask.columnReach)
        let trim = footprint(PageMask.trim)
        let rows = Int(2160 / PageMask.cell.height)
        // Test the actual erosion and dilation spans, without depending
        // on the order in which Core Animation batches its filters.
        func project(_ paper: Set<Int>) -> Set<Int> {
            let seeds = (0..<rows).filter { row in vertical.allSatisfy { paper.contains(row - $0) } }
            let grown = Set(seeds.flatMap { row in spread.map { row + $0 } })
            return Set((0..<rows).filter { row in trim.allSatisfy { grown.contains(row - $0) } })
        }
        let cells = { (height: Int) in Int(ceil(CGFloat(height) / PageMask.cell.height)) }
        let full = Set(0..<rows)
        precondition(project(full) == full)
        // The native horizontal opening rejects a 40 px control even
        // when its height alone would qualify it for the vertical pass.
        let side = footprint(PageMask.pageSide)
        precondition(!(0..<40).contains { x in side.allSatisfy { (0..<40).contains(x - $0) } })
        // Keep the same 480–576 physical pixel range at every cell size.
        for start in cells(480)...cells(576) {
            let photo = start..<(start + cells(640))
            precondition(project(full.subtracting(photo)) == full)
            let tallPhoto = start..<(start + cells(840))
            precondition(project(full.subtracting(tallPhoto)) == full)
            let gap = start..<(start + cells(1080))
            let separated = project(full.subtracting(gap))
            precondition(full.subtracting(gap).isSubset(of: separated))
            // A projected column may cross the gutter. Only actual rows
            // can admit it to the tint. FocusProbe.gutter tests that
            // intersection on the compositor with the same 1080 px gap.
        }

        // A full-width dark photo can remove every row vote. Require
        // enough continuous paper on both sides before bridging that gap.
        let span = CGFloat(extentInCells) * PageMask.cell.width
        precondition(span > 3840 * 0.4 && span <= 1568 - PageMask.cell.width)
        // A 960 px photo must fit inside one continuous band of a
        // 1,184 px sheet. Any interruption must prevent that projection.
        let frame = footprint(PageMask.frameProof)
        let frameSpan = CGFloat(frame.count - 1) * PageMask.cell.width
        precondition(frameSpan > 960 && frameSpan <= 1184 - 2 * PageMask.cell.width)
        let page = Set(0..<74)
        let interrupted = page.subtracting(36..<38)
        func containsRun(_ cells: Set<Int>) -> Bool {
            cells.contains { x in frame.allSatisfy { cells.contains(x - $0) } }
        }
        precondition(containsRun(page) && !containsRun(interrupted))
        let gapHeight = CGFloat(footprint(PageMask.frameGap).count - 1) * PageMask.photoStep
        precondition(gapHeight >= 592 && gapHeight < 720)
        // Short captions under a photograph still have column support.
        let body = Set(cells(720)..<cells(1220))
        for y in [1430, 1590] {
            precondition(project(body).contains(cells(y)))
        }
        let width = footprint(PageMask.rowWidth)
        let across = footprint(PageMask.rowGrow)
        let back = footprint(PageMask.rowTrim)
        func row(gap: Int) -> Set<Int> {
            let paper = Set(0..<240).subtracting(76..<(76 + gap))
            let seeds = paper.filter { x in width.allSatisfy { paper.contains(x - $0) } }
            let grown = Set(seeds.flatMap { x in across.map { x + $0 } })
            return Set((0..<240).filter { x in back.allSatisfy { grown.contains(x - $0) } })
        }
        // The coarse pass can bridge long lines of ink. Local votes
        // below must reject gaps inside that span in smaller windows.
        precondition(row(gap: 24).count == 240)
        precondition(row(gap: 60).count == 240)
        for gap in [80, 88] {
            precondition(row(gap: gap).isDisjoint(with: 80..<(76 + gap - 4)))
        }
        // Short text gaps close even next to the page edge. A taller
        // gutter stays clear and the mask never grows past the paper.
        let line = footprint(PageMask.lineGap)
        precondition(line == Set(-19...19))
        func closeLine(_ paper: Set<Int>) -> Set<Int> {
            let expanded = Set(paper.flatMap { y in line.map { y + $0 } })
            return Set(expanded.filter { y in line.allSatisfy { expanded.contains(y + $0) } })
        }
        for gap in [1, 26, 32, 33, 37, 38, 39, 40, 80] {
            let paper = Set(0..<160).subtracting(20..<(20 + gap))
            precondition(closeLine(paper) == (gap <= 38 ? Set(0..<160) : paper))
        }
        // Spaces within a long line provide local evidence even when
        // the bottom margin is zero. A solid meeting gap provides none.
        let localReach = footprint(PageMask.textGrow)
        let localTrim = footprint(PageMask.textTrim)
        func supported(_ paper: Set<Int>) -> Set<Int> {
            let grown = Set(paper.flatMap { x in localReach.map { x + $0 } })
            return Set((0..<240).filter { x in localTrim.allSatisfy { grown.contains(x - $0) } })
        }
        let blank = Set(0..<240).subtracting(76..<136)
        let footer = blank.union([90, 106, 122])
        precondition(row(gap: 60).intersection(supported(footer)).count == 240)
        for gap in [40, 60, 80] {
            let paper = Set(0..<240).subtracting(76..<(76 + gap))
            precondition(supported(paper).isDisjoint(with: 78..<(76 + gap - 2)))
        }

        // Replicate both sweeps across the coarse canvas, including the
        // overshoot past the bottom that is read back as the suffix.
        let height = Int(ceil((2160 + 2 * PageMask.cell.height) / PageMask.photoStep))
        let inset = footprint(PageMask.photoTrim)
        for gap in [6..<16, 10..<37, 50..<60] {
            let votes = Set(3..<(height - 4)).subtracting(gap)
            var grown = votes
            var step = 1
            while step < height + 6 {
                grown.formUnion(grown.map { $0 + step })
                step *= 2
            }
            let inside = grown.filter { grown.contains($0 + step - 1) }
            let photo = inside.filter { y in inset.allSatisfy { inside.contains(y - $0) } }
            precondition(Set(gap).isSubset(of: photo))
            precondition(photo.isSubset(of: Set(3..<(height - 4))))
        }

        // Build the real compositor graph with inert probes. A missing
        // filter must disable refinement without constructing a partial mask.
        for width in [3840, 3841, 5120] {
            let bounds = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: 2160 / scale)
            var probes: [Double] = []
            var alignment: [CGPoint] = []
            var sideSamples = 0
            var layers: [TestBackdrop] = []
            func mask(missing: String? = nil, supportsCapture: Bool = true) -> CALayer? {
                PageMask.make(bounds: bounds, scale: scale, paper: NSObject(),
                              filter: { name, _ in name == missing ? nil : TestFilter() },
                              matrix: { values, _ in
                                  precondition(values.count == 20)
                                  return TestFilter()
                              }, probe: { filters, sampleScale in
                                  if sampleScale == 1 {
                                      let samples = filters.compactMap { ($0 as? TestFilter)?.redOffset }
                                      alignment.append(contentsOf: samples)
                                  }
                                  // The inset and full masks each need one
                                  // 32 px contrast sample for both polarities.
                                  if sampleScale == 0.25, filters.contains(where: {
                                      ($0 as? TestFilter)?.redOffset == CGPoint(x: 32 / scale, y: 0)
                                  }) { sideSamples += 1 }
                                  probes.append(sampleScale)
                                  guard supportsCapture else { return CALayer() }
                                  let layer = TestBackdrop()
                                  layers.append(layer)
                                  return layer
                              })
            }
            let live = mask()
            precondition(live?.frame == bounds)
            // Native probes share one source. Keep the sheet and inner
            // edge votes reduced even when the backing scale changes.
            let horizontal: [Double] = [1, 0.25, 1, 1, 1] + Array(repeating: 0.25, count: 9) + [1, 1]
            let vertical: [Double] = [0.25, 0.25, 0.25, 1, 0.5, 0.25, 1]
            precondition(probes == horizontal + vertical)
            precondition(sideSamples == 2)
            let row = CGPoint(x: 0, y: 2 / scale)
            let column = CGPoint(x: 2 / scale, y: 0)
            precondition(alignment == [row, CGPoint(x: 0.5 / scale, y: 2 / scale), row,
                                       column, row, column, row, column, row, column])
            let source = layers[0]
            precondition(live?.sublayers?.count == 2 && live?.sublayers?.first === source)
            precondition(source.captureOnly && source.frame == bounds && source.groupName != nil)
            for (layer, resolution) in zip(layers, probes).dropFirst() {
                precondition(!layer.captureOnly)
                precondition((layer.groupName == source.groupName) == (resolution == 1))
            }
            let coverage = live?.sublayers?.last
            precondition(coverage?.frame.origin == CGPoint(x: -PageMask.cell.width / scale,
                                                           y: -PageMask.cell.height / scale))
            precondition(mask(missing: "lanczosResize") == nil)
            precondition(mask(missing: "chromaticAberration") == nil)
            precondition(mask(supportsCapture: false) == nil)
            precondition(coverage?.mask != nil && coverage?.opacity == 1)
        }
    }

    private final class TestBackdrop: CALayer {
        @objc dynamic var captureOnly = false
        @objc dynamic var groupName: String?
    }

    private final class TestFilter: NSObject {
        var redOffset: CGPoint?
        override func setValue(_ value: Any?, forUndefinedKey key: String) {
            if key == "inputRedOffset" { redOffset = (value as? NSValue)?.pointValue }
        }
    }

    @MainActor
    static func main() {
        checkBrightness()
        checkSettings()
        checkArea()
        checkFocus(scale: 1)
        checkFocus(scale: 2)
        // The same in-between signal must retain either state. A bad
        // sample cannot change the threshold used on the next frame.
        var active = false
        for (bin, expected): (Double, Bool) in [(5, false), (6, true), (.nan, true),
                                               (5, true), (4, false), (.infinity, false)] {
            active = AreaThreshold.standard.shouldHold(luma: bin / 64, active: active)
            precondition(active == expected)
        }
        print("PASS brightness, saved settings, area thresholds, focus and display hysteresis")
    }
}
