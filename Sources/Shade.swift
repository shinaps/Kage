import AppKit
import QuartzCore

/// The compositor reduces the backdrop to a single uniform tint. No pixel
/// buffers, images, or window lists are delivered to this process.
@MainActor
final class Shade: NSObject, CALayerDelegate {
    let frame: CGRect
    private let panel: NSPanel
    private let backdrop: CALayer
    private let enter: [NSObject]
    private let hold: [NSObject]
    private let makeAmount: (Int) -> NSObject?
    private var amount: NSObject
    private var active = false

    init?(screen: NSScreen, strength: Int) {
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
        // Alpha encodes the bright fraction at each sample. Convert it to
        // gray before averaging. Scale the votes so 8% and 10% land in
        // separate bins of the compositor's 1/64 luma signal on these 4K panels.
        let white: [Float] = [0, 0, 0, 0, 1]
        let vote: [Float] = [0.895, 0, 0, 0, 0]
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
              let gray = matrix(vote + vote + vote + white, premultiplied: true),
              let average = filter("averageColor"),
              let on = tint(0.084), let keep = tint(0.069),
              let initial = intensity(strength),
              let spread = filter("gaussianBlur", requiring: ["inputRadius", "inputNormalizeEdges"]) else { return nil }
        // averageColor alone leaves stale pixels outside a damaged rectangle.
        // Spread the already constant alpha to invalidate the far corners.
        // No document, text or control is blurred.
        let bounds = screen.frame
        spread.setValue(Float(0.5 * max(bounds.width, bounds.height)), forKey: "inputRadius")
        spread.setValue(true, forKey: "inputNormalizeEdges")
        makeAmount = intensity
        amount = initial
        enter = [paper, gray, average, on, spread]
        hold = [paper, gray, average, keep, spread]
        frame = bounds
        backdrop = layer
        panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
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
        layer.frame = view.bounds
        layer.setValue(true, forKey: "windowServerAware")
        layer.setValue(0.0625, forKey: "scale")
        layer.setValue(UUID().uuidString, forKey: "groupName")
        layer.setValue(true, forKey: "usesGlobalGroupNamespace")
        layer.setValue(true, forKey: "reducesCaptureBitDepth")
        layer.filters = enter + [initial]
        layer.delegate = self
        layer.setValue(true, forKey: "tracksLuma")
        layer.setValue(true, forKey: "allowsFilteredLuma")
        layer.setValue(0.016, forKey: "lumaUpdateRate")
        root.addSublayer(layer)
        // Keep the macOS 27 initialization order tested on both displays.
        // Re-enable hosting after disabling flattening so the compositor
        // receives the live backdrop tree, even if hosting was already on.
        panel.setValue(false, forKey: "shouldAutoFlattenLayerTree")
        panel.setValue(false, forKey: "canHostLayersInWindowServer")
        panel.setValue(true, forKey: "canHostLayersInWindowServer")
        DisplaySpace.shade?.pin(panel)
        panel.orderFrontRegardless()
    }

    static func shouldHold(luma: Double, active: Bool) -> Bool {
        guard luma.isFinite else { return active }
        return luma >= (active ? 5.0 / 64 : 6.0 / 64)
    }

    // The signal may lag several refreshes. It only selects which threshold
    // to retain in the 8–10% band. Actual drawing uses the current composition.
    @objc func backdropLayer(_ layer: CALayer, didChangeLuma value: Double) {
        guard layer === backdrop else { return }
        let next = Self.shouldHold(luma: value, active: active)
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
        backdrop.filters = (active ? hold : enter) + [amount]
        CATransaction.commit()
    }

    func close() {
        backdrop.delegate = nil
        panel.orderOut(nil)
        panel.close()
    }
}
