import AppKit
import ScreenCaptureKit

// Two identical desktops can require different shade states. Keep the
// reference sheet constant while the second sheet changes the total area.
@main @MainActor enum DualProbe {
    enum Failure: Error { case displays, capture, excluded }

    @MainActor struct Desktop {
        let panel: NSPanel
        let first: NSView
        let extra: NSView
        let filter: SCContentFilter

        init(_ screen: NSScreen, _ content: SCShareableContent) throws {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                  let display = content.displays.first(where: { $0.displayID == id }),
                  display.width == 3840, display.height == 2160 else { throw Failure.displays }
            filter = SCContentFilter(display: display, excludingWindows: [])
            panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.backgroundColor = NSColor(srgbRed: 0.36, green: 0.36, blue: 0.36, alpha: 1)
            first = NSView(frame: CGRect(x: 640, y: 720, width: 720, height: 720))
            extra = NSView(frame: CGRect(x: 1920, y: 720, width: 640, height: 720))
            for page in [first, extra] {
                page.wantsLayer = true
                page.layer?.backgroundColor = NSColor.white.cgColor
                panel.contentView!.addSubview(page)
            }
        }

        func sample(_ config: SCStreamConfiguration, columns: [Int] = [100, 208, 240, 320], row: Int = 108) async throws -> [Int] {
            let shot = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config)
            guard let image = shot.imageBuffer, CVPixelBufferGetWidth(image) == 384,
                  CVPixelBufferGetHeight(image) == 216, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Failure.capture }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self)
            else { throw Failure.capture }
            return columns.map { Int(bytes[row * CVPixelBufferGetBytesPerRow(image) + $0 * 4 + 1]) }
        }
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        // A bare executable next to Resources/Info.plist can inherit
        // Kage's bundle identifier and disappear from its analysis feed.
        guard Bundle.main.bundleIdentifier != "jp.shinaps.Kage" else { throw Failure.excluded }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let screens = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
        guard screens.count == 2 else { throw Failure.displays }
        let desktops = try screens.map { try Desktop($0, content) }
        defer { for desk in desktops { desk.panel.orderOut(nil) } }
        let config = SCStreamConfiguration()
        config.width = 384
        config.height = 216
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        var rows = [[Int]]()
        if CommandLine.arguments.contains("--threshold") {
            // Start below the release threshold, approach from below,
            // then place exactly 10% white at every offset of a 16 pt tile.
            // A stale frame must fail even when its background looks right.
            // Repeat the half-tile inset in a physical display corner.
            for offset in 0...16 {
                let corner = offset == 16
                for width in [720, 1040, 1152] {
                    for (side, desk) in desktops.enumerated() {
                        desk.extra.isHidden = true
                        desk.first.frame = CGRect(x: corner ? 8 : 640 + offset,
                                                  y: corner ? 8 : 720 + offset, width: width, height: 720)
                        if offset == 0 && width == 720 {
                            let gray = side == 0 ? 0.12 : 0.36
                            desk.panel.backgroundColor = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
                            desk.panel.orderFrontRegardless()
                        }
                    }
                    try await Task.sleep(for: .milliseconds(460))
                    for (side, desk) in desktops.enumerated() {
                        let values = try await desk.sample(config,
                            columns: corner ? [40, 90, 110, 320] : [100, 155, 173, 320], row: corner ? 180 : 108)
                        rows.append([offset, width, side] + values)
                    }
                }
            }
            print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
            return
        }
        // The three layouts occupy 6.25%, 9.03% and 11.81%. No single
        // sheet reaches 10%. Revisit the middle layout from both sides.
        let phases = [[0, 0], [320, 320], [640, 320], [320, 320], [320, 640],
                      [640, 640], [0, 320], [320, 640], [320, 320], [0, 0]]
        for (index, widths) in phases.enumerated() {
            for (desk, width) in zip(desktops, widths) {
                desk.extra.isHidden = width == 0
                desk.extra.setFrameSize(CGSize(width: width, height: 720))
                if index == 0 { desk.panel.orderFrontRegardless() }
            }
            // Test the final static frame without an artificial animation.
            try await Task.sleep(for: .milliseconds(520))
            for (side, desk) in desktops.enumerated() {
                let values = try await desk.sample(config)
                rows.append([index, side] + values)
            }
        }
        print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
    }
}
