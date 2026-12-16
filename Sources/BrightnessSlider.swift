import SwiftUI

struct BrightnessSlider: View {
    // Allow more attenuation than 50% on white pages while keeping
    // the black print distinguishable.
    static let minimumBrightness = 30
    let title: String
    @Binding var strength: Int

    // Keep saved settings and mask opacity in the same units. Only the UI
    // expresses the amount of light retained, with unmodified white at 100%.
    var brightness: Double {
        get { Double(100 - strength) }
        nonmutating set { strength = 100 - Int(newValue.rounded()) }
    }

    var body: some View {
        let percent = "\(Int(brightness))%"
        VStack(spacing: 8) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(percent).monospacedDigit().bold()
            }
            Slider(value: Binding(get: { brightness }, set: { brightness = $0 }), in: Double(Self.minimumBrightness)...100)
                .accessibilityLabel(title)
                .accessibilityValue(percent)
        }
    }
}
