/// Kage estimates coverage from downsampled pixels. Avoid the extremes
/// where tiny controls or a narrow strip of desktop dominate the decision.
struct AreaThreshold: Equatable {
    static let range = 5...95
    static let standard = AreaThreshold(10)
    let percent: Int
    var releasePercent: Int { percent - 2 }

    init(_ value: Int) {
        percent = min(Self.range.upperBound, max(Self.range.lowerBound, value))
    }

    // The compositor reports luma in 1/64 steps. On the two 4K displays
    // a 0.79 vote spans 50 steps, so each step covers two percentage points.
    // Offset odd settings by half a step so e.g. 9% and 10% remain distinct.
    static let vote: Float = 0.79
    var offset: Float { (percent.isMultiple(of: 2) ? 0.75 : 0.25) / 64 }
    private func bin(active: Bool) -> Int {
        (active ? releasePercent : percent) / 2 + 1
    }

    // Center the 1000× alpha ramp on the selected luma step.
    func cutoff(active: Bool) -> Float {
        Float(bin(active: active)) / 64 - 0.0005
    }

    func shouldHold(luma: Double, active: Bool) -> Bool {
        guard luma.isFinite else { return active }
        return luma * 64 >= Double(bin(active: active))
    }
}
