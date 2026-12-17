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
    static func checkFocus() {
        let bounds = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let root = CALayer()
        let tint = CALayer()
        root.addSublayer(tint)
        var sensors = [CALayer]()
        let focus = RectFocus(bounds: bounds, makeSensors: { count in
            sensors = (0..<count).map { _ in CALayer() }
            return sensors
        }, makeSafety: { _ in CALayer() })

        func scan(_ paper: [CGRect]) {
            focus.start(on: tint)
            let stale = sensors[0]
            focus.backdropLayer(stale, didChangeLuma: .nan)
            precondition(tint.mask == nil)
            for _ in 0..<16 {
                let batch = sensors
                for sensor in batch where sensor.superlayer != nil {
                    let r = sensor.frame
                    let area = paper.reduce(CGFloat.zero) { sum, page in
                        let part = r.intersection(page)
                        return part.isNull ? sum : sum + part.width * part.height
                    }
                    let share = area / (r.width * r.height)
                    focus.backdropLayer(sensor, didChangeLuma: share * Double(AreaThreshold.vote))
                }
                if tint.mask != nil { break }
            }
            precondition(tint.mask != nil)
            focus.backdropLayer(stale, didChangeLuma: 0)
            precondition(tint.mask != nil)
        }

        func contains(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let shape = tint.mask?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
            return shape?.path?.contains(CGPoint(x: x, y: y)) == true
        }

        // A tall page may straddle two columns without filling either.
        for page in [CGRect(x: 1520, y: 0, width: 800, height: 1200),
                     CGRect(x: 1600, y: 0, width: 640, height: 1440),
                     CGRect(x: 1620, y: 0, width: 600, height: 1440),
                     CGRect(x: 1620, y: 216, width: 600, height: 1728),
                     CGRect(x: 1470, y: 0, width: 420, height: 2160)] {
            scan([page])
            for y in [page.minY + 8, page.midY, page.maxY - 8] {
                precondition(contains(page.midX, y))
            }
            focus.stop()
        }

        // A full-width photo inside a continuous sheet must not turn
        // into a cutout. The gutters cross the paper above and below it.
        for height: CGFloat in [590, 720, 740] {
            scan([CGRect(x: 640, y: 130, width: 2560, height: height),
                  CGRect(x: 640, y: 2030 - height, width: 2560, height: height)])
            for x: CGFloat in [680, 1920, 3160] {
                for y: CGFloat in [360, 1080, 1800] { precondition(contains(x, y)) }
            }
            precondition(!contains(200, 1080))
            focus.stop()
        }

        scan([CGRect(x: 640, y: 0, width: 2560, height: 560),
              CGRect(x: 640, y: 880, width: 2560, height: 560)])
        for x: CGFloat in [680, 1920, 3160] {
            for y: CGFloat in [360, 720, 1080] { precondition(contains(x, y)) }
        }
        focus.stop()

        // A two-row gallery need not align with the three scan rows.
        let slides = [CGRect(x: 275, y: 1109, width: 1073, height: 705),
                      CGRect(x: 2492, y: 1109, width: 1073, height: 705)]
        let avatars = [CGRect(x: 660, y: 585, width: 300, height: 300),
                       CGRect(x: 2878, y: 585, width: 300, height: 300)]
        for gallery in [slides, slides + avatars] {
            scan(gallery)
            for (slide, avatar) in zip(slides, avatars) {
                for x in [slide.minX + 45, slide.maxX - 45] {
                    precondition(contains(x, 1120) && contains(x, 1800))
                    if gallery == slides { precondition(!contains(x, 960)) }
                }
                precondition(!contains(avatar.midX, avatar.maxY))
                precondition(!contains(avatar.midX, avatar.midY))
            }
            focus.stop()
        }

        for height: CGFloat in [300, 400] {
            scan([CGRect(x: 640, y: 0, width: 2560, height: height),
                  CGRect(x: 640, y: 1440 - height, width: 2560, height: height)])
            precondition(contains(1920, 8) && contains(1920, 1432))
            focus.stop()
        }

        // The page ends partway through a column. Isolated avatars
        // across the gap cannot extend that edge to the next column.
        let speakers = [420, 920, 1420].map { CGRect(x: 3140, y: $0, width: 200, height: 200) }
        scan([CGRect(x: 275, y: 360, width: 2630, height: 1440)] + speakers)
        for speaker in speakers {
            precondition(contains(2890, speaker.midY))
            precondition(!contains(speaker.minX, speaker.midY))
        }
        focus.stop()

        // Slide a sheet across a column. The corners may contribute
        // only a small fraction of a cell on either side.
        for offset in stride(from: CGFloat.zero, through: 640, by: 16) {
            scan([CGRect(x: offset, y: 0, width: 2560, height: 300),
                  CGRect(x: offset, y: 1140, width: 2560, height: 300)])
            for x in [offset + 8, offset + 2552] {
                for y: CGFloat in [160, 720, 1280] { precondition(contains(x, y)) }
            }
            focus.stop()
        }

        scan([bounds])
        precondition(contains(1, 1) && contains(3839, 2159))
        focus.stop()

        scan([CGRect(x: 65, y: 55, width: 1150, height: 610),
              CGRect(x: 3250, y: 1495, width: 520, height: 610)])
        precondition(contains(640, 360) && contains(3510, 1800) && !contains(1920, 1080))
        focus.stop()

        // A sheet across the right gutter must not join the two
        // independent left panels across their dark participant.
        scan([CGRect(x: 65, y: 55, width: 1150, height: 610),
              CGRect(x: 65, y: 1495, width: 1150, height: 610),
              CGRect(x: 1900, y: 55, width: 1800, height: 2050)])
        precondition(!contains(640, 1080) && contains(2560, 1080))
        focus.stop()

        // A participant separating bright panels must stay outside all
        // solid rectangles, including on diagonals and inside an L.
        for layout in [[0, 2], [0, 8], [0, 1, 4], [0, 1, 6, 7], [0, 2, 4, 6, 8]] {
            let grid = (0..<9).map {
                CGRect(x: 65 + 1280 * ($0 % 3), y: 55 + 720 * ($0 / 3), width: 1150, height: 610)
            }
            scan(layout.map { grid[$0] })
            for (i, tile) in grid.enumerated() {
                precondition(contains(tile.midX, tile.midY) == layout.contains(i))
            }
            focus.stop()
            precondition(tint.mask == nil && sensors.allSatisfy { $0.superlayer == nil })
        }
    }

    @MainActor
    static func main() {
        checkBrightness()
        checkSettings()
        checkArea()
        checkFocus()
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
