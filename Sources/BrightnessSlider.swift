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
        PercentSlider(title: title, range: Self.minimumBrightness...100,
                      value: Binding(get: { brightness }, set: { brightness = $0 }))
    }
}

struct AreaSlider: View {
    @Binding var threshold: AreaThreshold

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PercentSlider(title: "補正を始める面積", range: AreaThreshold.range,
                          value: Binding(get: { Double(threshold.percent) },
                                         set: { threshold = AreaThreshold(Int($0)) }))
            Text("明るい部分が約\(threshold.percent)％で開始、\(threshold.releasePercent)％未満で解除します。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct PercentSlider: View {
    let title: String
    let range: ClosedRange<Int>
    @Binding var value: Double

    private func update(_ newValue: Double) {
        let next = min(Double(range.upperBound), max(Double(range.lowerBound), newValue.rounded()))
        if value != next { value = next }
    }

    var body: some View {
        let percent = "\(Int(value))%"
        VStack(spacing: 8) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(percent).monospacedDigit().bold()
            }
            // Round the binding instead of drawing a tick for every percent.
            Slider(value: Binding(get: { value }, set: update),
                   in: Double(range.lowerBound)...Double(range.upperBound))
                .accessibilityLabel(title)
                .accessibilityValue(percent)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: update(value + 1)
                    case .decrement: update(value - 1)
                    @unknown default: break
                    }
                }
        }
    }
}
