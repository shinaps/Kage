import AppKit
import QuartzCore

@MainActor
func floatingPanel(frame: CGRect, level: NSWindow.Level) -> NSPanel {
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.level = level
    panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
    panel.isExcludedFromWindowsMenu = true
    panel.setFrame(frame, display: false)
    return panel
}

@MainActor
final class Overlay {
    let frame: CGRect
    private let panel: NSPanel
    private let shade = CALayer()
    private let blankHold = BlankHold()
    private var active = false

    init(screen: NSScreen) {
        frame = screen.frame
        panel = floatingPanel(frame: frame, level: .statusBar)
        // Floating windows default to transient and vanish in Mission Control.
        // Only the click-through shade should stay over the moving thumbnails.
        panel.collectionBehavior.insert(.stationary)
        // Don't animate the screen-sized mask away as a desktop goes dark.
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        // These full-display panels have no controls. Do not present
        // them as empty dialogs ahead of the brightness adjustment.
        panel.setAccessibilityElement(false)
        panel.setAccessibilityRole(.unknown)
        panel.setAccessibilitySubrole(nil)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let root = CALayer()
        view.layer = root
        view.wantsLayer = true
        panel.contentView = view
        shade.frame = view.bounds
        shade.backgroundColor = NSColor.black.cgColor
        shade.opacity = 0
        root.addSublayer(shade)
        DisplaySpace.shade?.pin(panel)
    }

    func captureReady() {
        panel.title = "Kage"
        panel.orderFrontRegardless()
    }

    func update(_ coverage: Coverage, common: Int) {
        blankHold.cancel()
        active = coverage.needsUniformShade(previous: active)
        draw(common: common)
    }

    // A missing frame can bridge a Space transition. A real dark reading
    // always clears immediately, even during this grace period.
    func blank() {
        guard active else { return }
        blankHold.begin { [weak self] in
            self?.active = false
            self?.draw(common: 0)
        }
    }

    func draw(common: Int) {
        let opacity = active ? Float(common) / 100 : 0
        guard shade.opacity != opacity else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.opacity = opacity
        CATransaction.commit()
    }

    func clearImage() {
        blankHold.cancel()
        active = false
        panel.orderOut(nil)
    }
}
