import AppKit
import QuartzCore

/// The compositor reduces the backdrop to a single uniform tint. No pixel
/// buffers, images, or window lists are delivered to this process.
@MainActor
final class Shade: NSObject, CALayerDelegate {
    let frame: CGRect
    let backingScale: CGFloat
    private let panel: NSPanel
    private let backdrop: CALayer
    private let tintGroup = CALayer()
    private struct Gates {
        let threshold: AreaThreshold
        let enter: [NSObject]
        let hold: [NSObject]
    }
    private let makeGates: (AreaThreshold) -> Gates?
    private var gates: Gates
    private let makeAmount: (Int) -> NSObject?
    private var amount: NSObject
    private var active = false
    private let live: CALayer?

    init?(screen: NSScreen, strength: Int, threshold: AreaThreshold, focusEnabled: Bool) {
        guard let type = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let factory = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let layer = type.init()
        let make = NSSelectorFromString("filterWithType:")
        guard factory.responds(to: make),
              ["setScale:", "setGroupName:", "setWindowServerAware:", "setUsesGlobalGroupNamespace:",
               "setReducesCaptureBitDepth:", "setTracksLuma:", "setAllowsFilteredLuma:", "setLumaUpdateRate:"]
                .allSatisfy({ layer.responds(to: NSSelectorFromString($0)) }) else { return nil }
        func filter(_ name: String, requiring keys: [String] = []) -> NSObject? {
            guard let filter = factory.perform(make, with: name)?.takeUnretainedValue() as? NSObject
            else { return nil }
            // A filter can still exist after a private input was removed.
            // KVC writes to unknown keys can raise Objective-C exceptions.
            if keys.isEmpty { return filter }
            let inputs = NSSelectorFromString("inputKeys")
            guard filter.responds(to: inputs),
                  let available = filter.perform(inputs)?.takeUnretainedValue() as? [String],
                  keys.allSatisfy(available.contains) else { return nil }
            return filter
        }
        func matrix(_ values: [Float], premultiplied: Bool = false) -> NSObject? {
            guard let f = filter("colorMatrix", requiring: ["inputColorMatrix", "inputPremultipliedValues"])
            else { return nil }
            let value = values.withUnsafeBytes {
                NSValue(bytes: $0.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
            }
            f.setValue(value, forKey: "inputColorMatrix")
            f.setValue(premultiplied, forKey: "inputPremultipliedValues")
            return f
        }
        // Turn each bright sample into a gray vote before averaging.
        let white: [Float] = [0, 0, 0, 0, 1]
        let luma: [Float] = [0.21, 0.71, 0.08, 0, -0.657]
        func tint(_ threshold: Float) -> NSObject? {
            matrix([Float](repeating: 0, count: 15) + [1000, 0, 0, 0, -1000 * threshold])
        }
        // Scale the saturated black alpha in the existing low-resolution
        // pass. A separate opacity group composites both full-size panels.
        func intensity(_ percent: Int) -> NSObject? {
            matrix([Float](repeating: 0, count: 18) + [Float(percent) / 100, 0],
                   premultiplied: true)
        }
        guard let paper = matrix(white + white + white + luma.map { $0 * 75 }),
              let average = filter("averageColor"),
              let initial = intensity(strength),
              let spread = filter("gaussianBlur", requiring: ["inputRadius", "inputNormalizeEdges"]) else { return nil }
        // averageColor alone leaves stale pixels outside a damaged rectangle.
        // Spread the already constant alpha to invalidate the far corners.
        // No document, text or control is blurred.
        let bounds = screen.frame
        spread.setValue(Float(0.5 * max(bounds.width, bounds.height)), forKey: "inputRadius")
        spread.setValue(true, forKey: "inputNormalizeEdges")
        func gates(for threshold: AreaThreshold) -> Gates? {
            let vote: [Float] = [AreaThreshold.vote, 0, 0, 0, threshold.offset]
            guard let gray = matrix(vote + vote + vote + white, premultiplied: true),
                  let on = tint(threshold.cutoff(active: false)),
                  let keep = tint(threshold.cutoff(active: true)) else { return nil }
            return Gates(threshold: threshold, enter: [paper, gray, average, on, spread],
                         hold: [paper, gray, average, keep, spread])
        }
        guard let first = gates(for: threshold) else { return nil }
        makeAmount = intensity
        amount = initial
        makeGates = gates(for:)
        self.gates = first
        frame = bounds
        backingScale = screen.backingScaleFactor
        backdrop = layer
        panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        // Separate groups keep the probes from sampling one another.
        func configure(_ tile: CALayer, scale: Double, track: Bool, filters: [NSObject]) {
            tile.frame = localBounds
            tile.setValue(true, forKey: "windowServerAware")
            tile.setValue(scale, forKey: "scale")
            tile.setValue(UUID().uuidString, forKey: "groupName")
            tile.setValue(true, forKey: "usesGlobalGroupNamespace")
            tile.setValue(true, forKey: "reducesCaptureBitDepth")
            tile.filters = filters
            if track {
                tile.setValue(true, forKey: "tracksLuma")
                tile.setValue(true, forKey: "allowsFilteredLuma")
                tile.setValue(0.016, forKey: "lumaUpdateRate")
            }
        }
        // Treat focus as optional. If a system update removes a probe
        // filter, the independent full-display protection still works.
        live = PageMask.make(bounds: localBounds, scale: screen.backingScaleFactor,
                             paper: paper, filter: filter, matrix: matrix) { filters, scale in
            let tile = type.init()
            configure(tile, scale: scale, track: false, filters: filters)
            return tile
        }
        super.init()
        guard panel.responds(to: NSSelectorFromString("_setShouldAutoFlattenLayerTree:")),
              panel.responds(to: NSSelectorFromString("setCanHostLayersInWindowServer:")) else { return nil }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
                                    .ignoresCycle, .stationary]
        panel.isExcludedFromWindowsMenu = true
        panel.setFrame(bounds, display: false)
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        // Keep the control-free shade out of the list of accessible dialogs.
        panel.setAccessibilityElement(false)
        panel.setAccessibilityRole(.unknown)
        panel.setAccessibilitySubrole(nil)
        panel.title = "Kage"
        let view = NSView(frame: CGRect(origin: .zero, size: bounds.size))
        let root = CALayer()
        view.layer = root
        view.wantsLayer = true
        panel.contentView = view
        layer.delegate = self
        configure(layer, scale: Self.samplingScale(threshold), track: true, filters: first.enter + [initial])
        // Masking the filtered backdrop directly can darken the outer
        // 128 px a second time on a 4K display. Clip the
        // finished tint instead. Probes must still see the whole screen.
        tintGroup.frame = localBounds
        tintGroup.addSublayer(layer)
        // Install the mask before ordering the window in. Otherwise
        // its first transaction can show the whole-screen tint.
        tintGroup.mask = focusEnabled ? live : nil
        root.addSublayer(tintGroup)
        // Keep the macOS 27 initialization order tested on both displays.
        // Re-enable hosting after disabling flattening so the compositor
        // receives the live backdrop tree, even if hosting was already on.
        panel.setValue(false, forKey: "shouldAutoFlattenLayerTree")
        panel.setValue(false, forKey: "canHostLayersInWindowServer")
        panel.setValue(true, forKey: "canHostLayersInWindowServer")
        DisplaySpace.shade?.pin(panel)
        panel.orderFrontRegardless()
    }

    func setFocus(_ enabled: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintGroup.mask = enabled ? live : nil
        CATransaction.commit()
    }

    // At low area thresholds thin lines of ink can erase enough
    // samples to delay protection on the very first frame. Sample
    // every fourth pixel there, keeping the usual cost at 10% and up.
    private static func samplingScale(_ threshold: AreaThreshold) -> Double {
        threshold.percent < 10 ? 0.25 : 0.0625
    }

    // A new threshold must not retain dimming in the old hold band.
    func setThreshold(_ threshold: AreaThreshold) {
        guard let next = makeGates(threshold) else { return }
        gates = next
        backdrop.setValue(Self.samplingScale(threshold), forKey: "scale")
        active = false
        applyFilters()
    }

    // Only the hysteresis state waits for a notification. The compositor
    // already evaluates both the area and the page mask on every change.
    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard layer === backdrop else { return }
        let next = gates.threshold.shouldHold(luma: value, active: active)
        guard next != active else { return }
        active = next
        applyFilters()
    }

    func setStrength(_ strength: Int) {
        guard let next = makeAmount(strength) else { return }
        amount = next
        applyFilters()
    }

    private func applyFilters() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.filters = (active ? gates.hold : gates.enter) + [amount]
        CATransaction.commit()
    }

    func close() {
        backdrop.delegate = nil
        panel.orderOut(nil)
        panel.close()
    }
}
