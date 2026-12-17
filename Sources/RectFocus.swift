import AppKit
import QuartzCore

/// Fit a dominant document from scalar luma only. Keep full protection
/// unless both axes have a credible fit.
@MainActor
final class RectFocus: NSObject, CALayerDelegate {
    private weak var backdrop: CALayer?
    private let sensors: [CALayer]
    private let envelope = CALayer()
    private let box = CALayer()
    private let cover = CALayer()
    private let bounds: CGRect
    private var bands = [CGFloat]()
    private var batch = 0
    private var pending = Set<Int>()
    private var samples = [CGFloat]()
    private var target: CGRect?
    private var refined = false
    private let inset: CGFloat = 36
    private var missed = false
    private var retry: Task<Void, Never>?

    init(bounds: CGRect, sensors: [CALayer], guardLayer: CALayer) {
        precondition(sensors.count == 4)
        self.bounds = bounds
        self.sensors = sensors
        super.init()
        envelope.frame = bounds
        box.backgroundColor = NSColor.black.cgColor
        box.cornerRadius = 14
        cover.frame = bounds
        cover.backgroundColor = NSColor.black.cgColor
        envelope.addSublayer(guardLayer)
        envelope.addSublayer(box)
        envelope.addSublayer(cover)
        for sensor in sensors { sensor.delegate = self }
    }

    func start(on backdrop: CALayer) {
        guard let root = backdrop.superlayer else { return }
        self.backdrop = backdrop
        batch = 0
        target = nil
        refined = false
        box.frame = .zero
        cover.removeAllAnimations()
        cover.opacity = 1
        // Don't add the mask until there is a credible estimate.
        nextBatch()
        for sensor in sensors { root.insertSublayer(sensor, below: backdrop) }
    }

    func stop() {
        guard let backdrop else { return }
        retry?.cancel()
        retry = nil
        missed = false
        self.backdrop = nil
        pending.removeAll()
        for sensor in sensors { sensor.removeFromSuperlayer() }
        backdrop.mask = nil
        cover.removeAllAnimations()
    }

    // Retry a move immediately. On repeatedly ambiguous desktops let
    // the compositor rest between scans while the full tint stays live.
    private func rescan() {
        if !missed {
            missed = true
            nextBatch()
            return
        }
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard let self, self.backdrop != nil, !Task.isCancelled else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.nextBatch()
            CATransaction.commit()
        }
    }

    // More than four extra luma probes missed callbacks on the test Mac.
    // Scan eight columns and eight rows in batches, then narrow the probes
    // to the four edges of the document.
    private func nextBatch() {
        samples = [CGFloat](repeating: 0, count: 4)
        pending = Set(0..<4)
        let w = bounds.width / 8
        let h = bounds.height / 8
        for (i, sensor) in sensors.enumerated() {
            if let t = target {
                // A narrow page can straddle two equally bright strips
                // with neither fully covered. Reach into both strips on
                // the first pass, then track locally to avoid nearby UI.
                let pitch = i < 2 ? w : h
                let span = i < 2 ? t.width : t.height
                let reach = span <= 2 * pitch ? max(118, pitch * 0.7) : 118
                let radius: CGFloat = refined ? 58 : reach
                let x = [t.minX, t.maxX, t.minY, t.maxY][i]
                let r =
                    i < 2
                    ? CGRect(
                        x: x - radius, y: t.minY + t.height * 0.12, width: radius * 2, height: t.height * 0.76
                    )
                    : CGRect(
                        x: t.minX + t.width * 0.12, y: x - radius, width: t.width * 0.76, height: radius * 2)
                sensor.frame = r.intersection(bounds).integral
            } else {
                let offset = CGFloat(i + batch % 2 * 4)
                sensor.frame =
                    batch < 2
                    ? CGRect(x: offset * w, y: 0, width: w, height: bounds.height)
                    : CGRect(x: 0, y: offset * h, width: bounds.width, height: h)
            }
        }
    }

    static func extent(_ votes: ArraySlice<CGFloat>, length: CGFloat) -> ClosedRange<CGFloat>? {
        // Ignore thin rows of toolbar icons and weak outliers beside
        // a document. The relative floor scales with the page's size.
        guard let peak = votes.max(), peak > 0.08 else { return nil }
        let threshold = max(0.035, peak * 0.10)
        guard let first = votes.firstIndex(where: { $0 > threshold }),
            let last = votes.lastIndex(where: { $0 > threshold })
        else { return nil }
        // Separated panes are not a single document.
        guard votes[first...last].allSatisfy({ $0 > threshold }) else { return nil }
        let pitch = length / CGFloat(votes.count)
        let lo = (CGFloat(first - votes.startIndex) + 1 - votes[first] / peak) * pitch
        let hi = (CGFloat(last - votes.startIndex) + votes[last] / peak) * pitch
        return lo...hi
    }

    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard value.isFinite, let index = sensors.firstIndex(of: layer), pending.remove(index) != nil else {
            return
        }
        samples[index] = min(1, max(0, value / Double(AreaThreshold.vote)))
        guard pending.isEmpty, let backdrop else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if target == nil {
            if batch == 0 { bands = [] }
            bands += samples
            batch += 1
            if batch == 4 {
                batch = 0
                if let x = Self.extent(bands[0..<8], length: bounds.width),
                    let y = Self.extent(bands[8..<16], length: bounds.height)
                {
                    target = CGRect(
                        x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound,
                        height: y.upperBound - y.lowerBound)
                } else {
                    rescan()
                    return
                }
            }
        } else {
            // Allow some ink inside a white page. Ignore small changes
            // in the fitted edges so scrolling won't shake the box.
            let edges = sensors.enumerated().map { (i, s) in
                let r = s.frame
                let fraction = min(1, samples[i] / 0.955)
                switch i {
                case 0: return r.maxX - r.width * fraction
                case 1: return r.minX + r.width * fraction
                case 2: return r.maxY - r.height * fraction
                default: return r.minY + r.height * fraction
                }
            }
            let frame = CGRect(
                x: edges[0], y: edges[2], width: edges[1] - edges[0], height: edges[3] - edges[2])

            // Leave a solid core after both insets. One quantized luma
            // step alone is too weak to confirm that an edge is present.
            let minimum = 2 * inset + 8
            guard edges[1] - edges[0] > minimum, edges[3] - edges[2] > minimum,
                  samples.allSatisfy({ $0 > 0.02 })
            else {
                backdrop.mask = nil
                target = nil
                refined = false
                cover.removeAllAnimations()
                cover.opacity = 1
                rescan()
                return
            }
            missed = false
            if refined, let old = target,
                abs(old.minX - frame.minX) < 5, abs(old.maxX - frame.maxX) < 5,
                abs(old.minY - frame.minY) < 5, abs(old.maxY - frame.maxY) < 5
            {
                pending = Set(0..<4)
                return
            }
            target = frame
            // Keep the solid rectangle just inside the document. The
            // live perimeter can then follow motion between edge readings.
            box.frame = frame.insetBy(dx: inset, dy: inset).integral
            if !refined {
                refined = true
                backdrop.mask = envelope
                cover.opacity = 0
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = 0.48
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                cover.add(fade, forKey: "settle")
            }
        }
        nextBatch()
    }
}
