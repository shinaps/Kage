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
    static func main() {
        checkBrightness()
        // The same in-between signal must retain either state. A bad
        // sample cannot change the threshold used on the next frame.
        var active = false
        for (bin, expected): (Double, Bool) in [(5, false), (6, true), (.nan, true),
                                               (5, true), (4, false), (.infinity, false)] {
            active = Shade.shouldHold(luma: bin / 64, active: active)
            precondition(active == expected)
        }
        print("PASS brightness and display hysteresis")
    }
}
