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
        let sheet: [CGFloat] = [0, 0, 0, 0.2, 0.4, 0.2, 0, 0]
        let x = RectFocus.extent(sheet[...], length: 3840)
        precondition(x == 1680...2640)
        let panes: [CGFloat] = [0.5, 0.5, 0, 0, 0, 0.5, 0.5, 0]
        precondition(RectFocus.extent(panes[...], length: 3840) == nil)
        precondition(RectFocus.extent([0, 0.02, 0.03, 0][...], length: 3840) == nil)
        // An incomplete scan or a stale callback must never lift the tint.
        let root = CALayer()
        let tint = CALayer()
        root.addSublayer(tint)
        let sensors = (0..<4).map { _ in CALayer() }
        let focus = RectFocus(bounds: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                              sensors: sensors, guardLayer: CALayer())
        func report(_ values: [Double]) {
            for (layer, value) in zip(sensors, values) {
                focus.backdropLayer(layer, didChangeLuma: value * Double(AreaThreshold.vote))
            }
        }
        // Even if no strip is fully covered, both edge probes must
        // reach the paper before deciding it is safe to lift the tint.
        for page in [CGRect(x: 1620, y: 216, width: 600, height: 1728),
                     CGRect(x: 1470, y: 0, width: 420, height: 2160)] {
            focus.start(on: tint)
            for _ in 0..<5 {
                report(sensors.map { layer in
                    let r = layer.frame
                    let part = r.intersection(page)
                    return part.isNull ? 0 : part.width * part.height / (r.width * r.height)
                })
            }
            precondition(tint.mask != nil)
            focus.stop()
        }
        for _ in 0..<2 {
            focus.start(on: tint)
            report([.nan, 0])
            report([0, 1, 0.5, 0.5])
            report([0.5, 0.5, 0, 0])
            report([0, 0, 0.5, 0.5])
            report([0.5, 0.5, 0, 0])
            precondition(tint.mask == nil)
            report([0.5, 0.5, 0.5, 0.5])
            precondition(tint.mask != nil)
            focus.stop()
            report([1, 1, 1, 1])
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
