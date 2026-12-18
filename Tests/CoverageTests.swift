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
        session.threshold = AreaThreshold(25)
        let restored = Session(defaults: defaults)
        precondition(restored.threshold.percent == 25 && restored.strength == 50)
        restored.strength = 0
        restored.threshold = AreaThreshold(5)
        let original = Session(defaults: defaults)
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

    static func checkFocus(scale: CGFloat) {
        let bounds = CGRect(x: 0, y: 0, width: 3840 * scale, height: 2160 * scale)
        let layout = PageLayout(bounds: bounds)
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
            CGRect(x: x, y: y, width: w, height: h).applying(CGAffineTransform(scaleX: scale, y: scale))
        }
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        func expect(_ frames: [CGRect], excluding dark: [CGRect] = []) {
            func vote(_ r: CGRect) -> Double {
                precondition(!r.isEmpty && bounds.contains(r) && r.integral == r)
                let paper = frames.reduce(0) { $0 + area(r.intersection($1)) }
                let ink = dark.reduce(0) { $0 + area(r.intersection($1)) }
                return ((paper - ink) / area(r) * 50).rounded() / 50
            }
            let measured = layout.searches(layout.cells.map(vote)).map { region in
                var edges = PageEdges(region)
                for _ in 0..<48 where !edges.done {
                    edges.advance(edges.queries.map(vote))
                }
                precondition(edges.done)
                return edges.frame
            }
            precondition(measured.count == frames.count && frames.allSatisfy(measured.contains),
                         "expected \(frames), found \(measured)")
            let gaps = layout.outside(measured)
            precondition(gaps.allSatisfy { vote($0) == 0 })
            precondition((gaps + frames).reduce(0) { $0 + area($1) } == area(bounds))
        }

        expect([])
        expect([bounds])
        // An internal cut across the full document must leave both
        // the document and its photo under one rectangular shade.
        expect([rect(1056, 160, 1728, 1840)], excluding: [rect(1056, 680, 1728, 800)])
        expect([rect(60, 90, 3720, 1980)], excluding: [rect(60, 710, 3720, 740)])
        expect([rect(1320, 330, 1200, 1500)], excluding: [rect(1336, 780, 1168, 750)])
        expect([rect(1249, 0, 535, 2024), rect(2525, 0, 596, 2024)])
        expect([rect(1280, 0, 640, 2160), rect(2560, 720, 640, 720)])
        for inset in [0, 1, 205, 594] {
            expect([rect(1456 + inset, 0, 2384 - inset, 2024)])
        }
        for ids in [[0, 2], [0, 1], [0, 8], [0, 1, 3], [0, 1, 6, 7], [0, 2, 6, 8], [0, 4, 8], [0, 2, 4, 6, 8]] {
            expect(ids.map { rect(60 + 1260 * ($0 % 3), 90 + 680 * ($0 / 3), 1200, 620) })
        }
        expect([rect(440, 120, 960, 940), rect(2440, 120, 960, 940), rect(1440, 1100, 960, 940)])
        expect([rect(560, 720, 960, 720), rect(2320, 720, 960, 720),
                rect(1560, 90, 720, 590), rect(1560, 1480, 720, 590)])
        let pane = rect(1249, 785, 535, 590)
        let neighbor = rect(1792, 785, 500, 598)
        let bands = layout.protectionBands([pane, neighbor])
        let expanded = pane.insetBy(dx: -13, dy: -13)
        let support = bands.map { $0.0.intersection(expanded) }
        for band in support {
            let onNeighbor = band.intersection(neighbor)
            let onPane = band.intersection(pane)
            precondition(onNeighbor.isEmpty && onPane.isEmpty)
        }
        precondition(PageLayout(bounds: expanded).outside(support + [pane, neighbor]).isEmpty)
        for width in 16...1024 {
            for zone in [rect(0, 0, width, 1800), rect(0, 0, 1800, width)] {
                let factor = PageLayout.guardScale(zone)
                let short = min(zone.width, zone.height)
                precondition(factor * short >= min(short, 64))
                precondition(factor <= 1 && (factor == 0.125 || factor * short < 128))
            }
        }
        let quantum = 1 / (64 * Double(AreaThreshold.vote))
        let large = rect(1590, 160, 2250, 1700)
        let margin = rect(0, 160, 140, 1700)
        precondition(layout.guardLimit(large, share: 0) < quantum)
        precondition(layout.guardLimit(margin, share: 0) > quantum)
        precondition(layout.guardLimit(large, share: quantum) > 2 * quantum)
        let overlap = layout.outside([rect(0, 0, 1200, 900), rect(600, 0, 1200, 900)])
        precondition(overlap.reduce(0) { $0 + area($1) } == area(bounds) - area(rect(0, 0, 1800, 900)))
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
