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

    @MainActor
    static func main() {
        checkBrightness()
        checkSettings()
        checkArea()
        // The same in-between signal must retain either state. A bad
        // sample cannot change the threshold used on the next frame.
        var active = false
        for (bin, expected): (Double, Bool) in [(5, false), (6, true), (.nan, true),
                                               (5, true), (4, false), (.infinity, false)] {
            active = AreaThreshold.standard.shouldHold(luma: bin / 64, active: active)
            precondition(active == expected)
        }
        print("PASS brightness, saved settings, area thresholds and display hysteresis")
    }
}
