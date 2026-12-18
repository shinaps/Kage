import AppKit
import QuartzCore

/// A single display owns one cancellable search. Probes deliver aggregate
/// votes only. No screen image is copied to the application.
@MainActor
final class RectFocus: NSObject, CALayerDelegate {
    private let layout: PageLayout
    private let scale: CGFloat
    private let makeSensor: (Double) -> CALayer
    private let makeSafety: (CGFloat, Double) -> CALayer?
    private weak var target: CALayer?
    private var sensors = [CALayer]()
    private var readings = [Double?]()
    private var waiting: CheckedContinuation<[Double]?, Never>?
    private var timeout: Task<Void, Never>?
    private var search: Task<Void, Never>?
    private var pages = [CGRect]()
    private var weakSignal: Double?
    private var baseline = 0.0
    private var current = 0.0
    private var monitors = [Double]()
    private var checkingGaps = false
    private var rotation: Task<Void, Never>?
    private var idle: Task<Void, Never>?

    init(
        bounds: CGRect, scale: CGFloat, makeSensor: @escaping (Double) -> CALayer,
        makeSafety: @escaping (CGFloat, Double) -> CALayer?
    ) {
        layout = PageLayout(
            bounds: CGRect(origin: .zero, size: CGSize(width: bounds.width * scale, height: bounds.height * scale)))
        self.scale = scale
        self.makeSensor = makeSensor
        self.makeSafety = makeSafety
        super.init()
    }

    private func points(_ box: CGRect) -> CGRect {
        box.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    }

    func start(on layer: CALayer) {
        target = layer
        scan(protect: true)
    }

    func stop() {
        weakSignal = nil
        search?.cancel()
        search = nil
        rotation?.cancel()
        idle?.cancel()
        clear()
        target?.mask = nil
        target = nil
        pages = []
    }

    func changed(_ luma: Double) {
        current = luma
        if let signal = weakSignal, abs(signal - luma) >= 1.0 / 64 {
            // No candidate was found on a diffuse screen. A new
            // brightness bin should wake the slow periodic check now.
            weakSignal = nil
            search?.cancel()
            search = nil
            scan(protect: pages.isEmpty)
            return
        }
        guard search == nil, !pages.isEmpty, abs(current - baseline) >= 1.0 / 64 else { return }
        scheduleRefit()
    }

    private func scheduleRefit() {
        // Refit behind the existing shade. An interior edit must not
        // flash the desktop, even if it changes the display-wide vote.
        guard idle == nil else { return }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.search == nil else { return }
            self.scan(protect: false)
        }
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        timeout?.cancel()
        timeout = nil
        for layer in sensors {
            layer.delegate = nil
            layer.removeFromSuperlayer()
        }
        sensors = []
        monitors = []
        let reply = waiting
        waiting = nil
        reply?.resume(returning: nil)
    }

    private func observe(_ zones: [CGRect], scale: Double?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        readings = [Double?](repeating: nil, count: zones.count)
        sensors = zones.map { makeSensor(scale ?? PageLayout.guardScale($0)) }
        for (zone, layer) in zip(zones, sensors) {
            layer.frame = points(zone)
            layer.delegate = self
            if let target { target.superlayer?.insertSublayer(layer, below: target) }
        }
    }

    private func sample(_ zones: [CGRect], scale: Double?) async -> [Double]? {
        // macOS can omit initial callbacks above four concurrent probes.
        // Bound each wait so a lost callback cannot strand a full shade.
        var result = [Double]()
        for i in stride(from: 0, to: zones.count, by: 4) {
            guard !Task.isCancelled else { return nil }
            let batch = Array(zones[i..<min(zones.count, i + 4)])
            let values: [Double]? = await withCheckedContinuation { done in
                clear()
                waiting = done
                observe(batch, scale: scale)
                CATransaction.flush()
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(360))
                    guard !Task.isCancelled else { return }
                    self?.clear()
                }
            }
            guard let values else { return nil }
            result += values
        }
        return result
    }

    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard value.isFinite, let index = sensors.firstIndex(of: layer) else { return }
        let vote = min(1, max(0, value / Double(AreaThreshold.vote)))
        if !monitors.isEmpty {
            if checkingGaps {
                if vote > monitors[index] { scan(protect: true) }
                return
            }
            // A clipped strip on the physical display boundary
            // can brighten only on the inside. It cannot grow outward.
            let delta = vote - monitors[index]
            let strip = layer.frame
            let thickness = min(strip.width, strip.height) * scale
            if delta > 0.10 && vote * thickness > 1.2 {
                scan(protect: true)
            } else if abs(delta) > 0.10 {
                scheduleRefit()
            }
            return
        }
        readings[index] = vote
        guard !readings.contains(nil), let reply = waiting else { return }
        waiting = nil
        timeout?.cancel()
        reply.resume(returning: readings.compactMap { $0 })
    }

    // With more than four simultaneous sensors the last strips may
    // receive a change several seconds late. Alternate measured sets
    // only on multi-page displays. One page keeps its probes untouched.
    private func watch(_ strips: [CGRect], votes: [Double], gaps: [CGRect], limits: [Double]) {
        checkingGaps = false
        monitors = Array(votes.suffix(4))
        guard strips.count > 4 else { return }
        rotation = Task { [weak self] in
            var offset = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled, let self, self.search == nil else { return }
                self.clear()
                self.checkingGaps = offset >= strips.count
                let base = self.checkingGaps ? offset - strips.count : offset
                let areas = self.checkingGaps ? gaps : strips
                let reference = self.checkingGaps ? limits : votes
                let batch = base..<min(base + 4, areas.count)
                self.monitors = Array(reference[batch])
                self.observe(Array(areas[batch]), scale: self.checkingGaps ? nil : 1)
                offset += batch.count
                if offset == strips.count + gaps.count { offset = 0 }
            }
        }
    }

    // A moving window can keep exactly the same total bright area.
    // After it leaves a fitted frame, compare the four outer thirds using
    // one set of probes, instead of rebuilding a succession of edge
    // searches against different positions. Bound the wait for videos.
    private func waitForMotion() async {
        let b = layout.bounds
        let zones = PageEdges.edges.map { edge in
            let size = edge == .minXEdge || edge == .maxXEdge ? b.width : b.height
            return b.divided(atDistance: ceil(size / 3), from: edge).slice
        }
        guard var prior = await sample(zones, scale: 0.0625) else { return }
        // A luma notification may arrive a quarter-second apart. Require
        // two quiet intervals, including at the start of a slow drag.
        var moving = true
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let next = readings.compactMap { $0 }
            let changed = zip(prior, next).contains { abs($0 - $1) > 0.035 }
            if !moving && !changed { return }
            moving = changed
            prior = next
        }
    }

    private func scan(protect: Bool) {
        guard search == nil else { return }
        rotation?.cancel()
        idle?.cancel()
        idle = nil
        clear()
        let moved = protect && !pages.isEmpty
        if protect {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            target?.mask = nil
            CATransaction.commit()
            pages = []
        }
        search = Task { [weak self] in
            guard let self else { return }
            if moved { await self.waitForMotion() }
            var delay = 180
            while !Task.isCancelled {
                if await self.locate() { return }
                guard !Task.isCancelled else { return }
                self.clear()
                try? await Task.sleep(for: .milliseconds(self.weakSignal == nil ? delay : 3200))
                delay = min(2400, delay * 3)
            }
        }
    }

    /// Equal-sized conference tiles often repeat or mirror a measured
    /// frame. A template only saves a search if all eight lines agree.
    private func matchingTile(
        _ region: PageLayout.Search, like last: CGRect,
        in prior: PageLayout.Search
    ) async -> CGRect? {
        let box = region.limit
        guard region.seed == box, prior.limit == prior.seed else { return nil }
        func align(_ old: CGFloat, _ new: CGFloat, _ middle: CGFloat, _ pos: CGFloat, _ size: CGFloat) -> CGFloat {
            if old == new { return pos }
            if new == middle { return floor(middle - size / 2) }
            return 2 * middle - pos - size
        }
        let x = align(prior.limit.midX, box.midX, layout.bounds.midX, last.minX, last.width)
        let y = align(prior.limit.midY, box.midY, layout.bounds.midY, last.minY, last.height)
        let r = CGRect(origin: CGPoint(x: x, y: y), size: last.size)
        guard box.contains(r), layout.bounds.contains(r.insetBy(dx: -1, dy: -1)) else { return nil }
        let sides = PageEdges.edges
        let inside = sides.map { r.divided(atDistance: 1, from: $0).slice }
        let outside = sides.map { r.insetBy(dx: -1, dy: -1).divided(atDistance: 1, from: $0).slice }
        guard let votes = await sample(inside + outside, scale: 1),
            votes.prefix(4).allSatisfy({ $0 > 0.22 }),
            votes.suffix(4).allSatisfy({ $0 < 0.08 })
        else { return nil }
        return r
    }

    private func locate() async -> Bool {
        weakSignal = nil
        let initial = current
        // The compositor can stop returning votes on a motionless desktop.
        // Invalidate a single point by at most one 8-bit level, only while
        // measuring. Remove it on success, timeout and cancellation alike.
        let marker = CALayer()
        marker.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        marker.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255).cgColor
        // Continuous animation needlessly drives WindowServer at
        // display rate. About ten updates per second kept stationary
        // displays responsive to probes on the two 4K test displays.
        target?.superlayer?.insertSublayer(marker, at: 0)
        let pulse = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(105))
                guard !Task.isCancelled else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                marker.position.x = marker.position.x < 4 ? 7 : 2
                CATransaction.commit()
            }
        }
        defer {
            pulse.cancel()
            marker.removeFromSuperlayer()
        }
        guard let cells = await sample(layout.cells, scale: 0.125) else { return false }
        let candidates = layout.searches(cells).sorted {
            abs($0.limit.midX - layout.bounds.midX) > abs($1.limit.midX - layout.bounds.midX)
        }
        if candidates.isEmpty && current == initial {
            weakSignal = current
            return false
        }
        var found = [CGRect]()
        for region in candidates {
            if let first = found.first, let reference = candidates.first,
                let match = await matchingTile(region, like: first, in: reference)
            {
                found.append(match)
                continue
            }
            var fit = PageEdges(region)
            while !fit.done {
                let queries = fit.queries
                let native = queries.contains { min($0.width, $0.height) < 48 }
                guard let votes = await sample(queries, scale: native ? 1 : 0.25) else { return false }
                fit.advance(votes)
            }
            guard !fit.frame.isEmpty, min(fit.frame.width, fit.frame.height) >= 48 else { return false }
            found.append(fit.frame)
        }
        guard !found.isEmpty else { return false }
        let gaps = layout.outside(found).filter { min($0.width, $0.height) >= 16 }
            .sorted { $0.width * $0.height > $1.width * $1.height }
        guard let shares = await sample(gaps, scale: nil), !Task.isCancelled else { return false }
        // A page can move in the middle of a scan. Never teach the
        // outside guard that a newly uncovered sheet is normal.
        let area = layout.bounds.width * layout.bounds.height
        for (gap, share) in zip(gaps, shares) where share > 0.10 && gap.width * gap.height * share > area * 0.01 {
            return false
        }
        // Small translations or opposite resizes can leave the total
        // area unchanged. Measure both sides of every edge before
        // switching the same strips to change notifications.
        let strips = found.flatMap { frame in
            PageEdges.edges.map {
                frame.insetBy(dx: -1, dy: -1).divided(atDistance: 2, from: $0).slice.intersection(layout.bounds)
            }
        }
        guard let votes = await sample(strips, scale: 1), !Task.isCancelled else { return false }
        let limits = zip(gaps, shares).map { layout.guardLimit($0, share: $1) }
        watch(strips, votes: votes, gaps: gaps, limits: limits)
        paint(found, gaps: gaps, limits: limits)
        baseline = current
        search = nil
        // A resize can finish between measuring an edge and installing
        // its monitor, with no further callback on a stationary display.
        if abs(initial - current) >= 1.0 / 64 { scheduleRefit() }
        return true
    }

    private func paint(_ frames: [CGRect], gaps: [CGRect], limits: [Double]) {
        guard let target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let mask = CALayer()
        mask.frame = target.bounds
        for (gap, limit) in zip(gaps, limits) {
            if let guardLayer = makeSafety(limit, PageLayout.guardScale(gap)) {
                guardLayer.frame = points(gap)
                mask.addSublayer(guardLayer)
            }
        }
        for (edge, limit) in layout.protectionBands(frames) {
            guard let guardLayer = makeSafety(limit, 1) else { continue }
            guardLayer.frame = points(edge)
            mask.addSublayer(guardLayer)
        }
        let path = CGMutablePath()
        frames.forEach { path.addRect(points($0)) }
        let fill = CAShapeLayer()
        fill.frame = target.bounds
        fill.contentsScale = scale
        fill.path = path
        mask.addSublayer(fill)
        let prior = CAShapeLayer()
        prior.frame = target.bounds
        prior.contentsScale = scale
        let previous = CGMutablePath()
        (pages.isEmpty ? [layout.bounds] : pages).forEach { previous.addRect(points($0)) }
        prior.path = previous
        prior.opacity = 0
        mask.addSublayer(prior)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.25
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        prior.add(fade, forKey: "release")
        target.mask = mask
        pages = frames
    }
}
