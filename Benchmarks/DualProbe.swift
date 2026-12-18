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

        func sample(_ config: SCStreamConfiguration, columns: [Int] = [100, 208, 240, 320], row: Int = 108, count: Int = 1) async throws -> [Int] {
            let shot = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config)
            guard let image = shot.imageBuffer, CVPixelBufferGetWidth(image) == config.width,
                  CVPixelBufferGetHeight(image) == config.height, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Failure.capture }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self)
            else { throw Failure.capture }
            return (row..<(row + count)).flatMap { y in
                columns.map { Int(bytes[y * CVPixelBufferGetBytesPerRow(image) + $0 * 4 + 1]) }
            }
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
        if CommandLine.arguments.contains("--gap") {
            config.width = 3840
            config.height = 2160
            let desk = desktops[0]
            for screen in desktops {
                screen.first.isHidden = true
                screen.extra.isHidden = true
                screen.panel.orderFrontRegardless()
            }
            try await Task.sleep(for: .milliseconds(500))
            let columns = Array(0..<3840)
            let dark = try await desk.sample(config, columns: [100], row: 1080)[0]
            guard (80...105).contains(dark) else { throw Failure.capture }
            let page = 140..<1590
            // Only the background may take time to recover. Check the
            // entire sheet even when the first margin is still dimmed.
            func verify(_ row: [Int], extra: Range<Int> = 0..<0) -> Bool {
                var restored = true
                for x in columns {
                    if page.contains(x) || extra.contains(x) {
                        guard (120...145).contains(row[x]) else {
                            print("FAIL uncovered or doubled", page, extra, x, row[x])
                            exit(1)
                        }
                    } else if abs(row[x] - dark) > 2 { restored = false }
                }
                return restored
            }
            let start = CACurrentMediaTime()
            desk.first.frame = CGRect(x: page.lowerBound, y: 160, width: page.count, height: 1700)
            desk.first.isHidden = false
            var elapsed = 0
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(120))
                let row = try await desk.sample(config, columns: columns, row: 1080)
                if verify(row) {
                    elapsed = Int((CACurrentMediaTime() - start) * 1000)
                    break
                }
            }
            guard elapsed > 0 else { print("FAIL exterior"); exit(1) }
            print("Settled in ms", elapsed)
            // An independent page can shrink to a thin white strip
            // before the first layout search after its arrival finishes.
            for r in [2500..<3420, 1970..<3160, 2120..<2180, 2450..<3240, 0..<0] {
                desk.extra.frame = CGRect(x: r.lowerBound, y: 260, width: r.count, height: 1500)
                desk.extra.isHidden = r.isEmpty
                for _ in 0..<2 {
                    try await Task.sleep(for: .milliseconds(60))
                    let row = try await desk.sample(config, columns: columns, row: 1080)
                    _ = verify(row, extra: r)
                }
            }
            var settled = 0
            for tick in 0..<38 {
                try await Task.sleep(for: .milliseconds(150))
                let row = try await desk.sample(config, columns: columns, row: 1080)
                settled = verify(row) ? settled + 1 : 0
                if settled == 3 {
                    print("PASS restored margin after second sheet", tick)
                    return
                }
            }
            print("FAIL residue")
            exit(1)
        }
        if CommandLine.arguments.contains("--focus") {
            config.width = 3840
            config.height = 2160
            let desk = desktops[0]
            for screen in desktops {
                screen.first.isHidden = true
                screen.extra.isHidden = true
                screen.panel.orderFrontRegardless()
            }
            try await Task.sleep(for: .milliseconds(550))
            let baseline = try await desk.sample(config, columns: [100], row: 1080)[0]
            guard (80...105).contains(baseline) else { throw Failure.capture }
            func verify(_ pages: [Range<Int>]) async throws {
                let positions = Array(0..<3840)
                var settled = 0
                for tick in 1...48 {
                    try await Task.sleep(for: .milliseconds(tick == 1 ? 40 : 150))
                    let line = try await desk.sample(config, columns: positions, row: 1080)
                    let other = try await desktops[1].sample(config, columns: [100, 1920, 3700], row: 1080)
                    guard other.allSatisfy({ abs($0 - baseline) <= 2 }) else { print("FAIL other",baseline,other); exit(1) }
                    var clear = true
                    for x in positions {
                        if pages.contains(where: { $0.contains(x) }) {
                            guard (120...145).contains(line[x]) else {
                                print("FAIL uncovered or doubled", pages, tick, x, line[x])
                                exit(1)
                            }
                        } else if abs(line[x] - baseline) > 2 { clear = false }
                    }
                    settled = clear ? settled + 1 : 0
                    if settled >= 3 {
                        print("PASS restored exterior", pages, tick)
                        return
                    }
                }
                print("FAIL exterior", pages)
                exit(1)
            }
            func show(_ ranges: [Range<Int>], height: Int) {
                for (i, view) in [desk.first, desk.extra].enumerated() {
                    view.isHidden = i >= ranges.count
                    if !view.isHidden {
                        let r = ranges[i]
                        view.frame = CGRect(x: r.lowerBound, y: 1080 - height / 2, width: r.count, height: height)
                    }
                }
            }
            // Each thumbnail alone is below 5%. The gap must remain
            // legible even when their combined area starts the shade.
            for left in [1249..<1784, 1249..<1785, 1249..<1784, 1257..<1792] {
                let pair = [left, 2525..<3121]
                show(pair, height: 590)
                try await verify(pair)
            }
            // A horizontal scan through the center misses the new
            // corner after a diagonal move. Sample its 8x8 footprint.
            desk.first.setFrameOrigin(CGPoint(x: 1265, y: 793))
            for tick in 1...8 {
                try await Task.sleep(for: .milliseconds(35))
                let corner = try await desk.sample(config, columns: Array(1792..<1800), row: 777, count: 8)
                guard corner.allSatisfy({ (120...145).contains($0) }) else {
                    print("FAIL diagonal", tick, corner)
                    exit(1)
                }
            }
            print("PASS diagonal corner")
            show([], height: 0)
            try await Task.sleep(for: .milliseconds(600))
            for left in [1456, 1661, 1662, 1661, 1456] {
                let page = [left..<3840]
                show(page, height: 2024)
                try await verify(page)
            }
            // A slide change against the physical right edge must
            // never be mistaken for an expansion into the left pane.
            // Use the same display's steady white as the reference.
            // The two connected displays have different color profiles.
            let paper = try await desk.sample(config, columns: [2560], row: 1080)[0]
            guard (120...145).contains(paper) else { throw Failure.capture }
            let photo = NSView(frame: CGRect(x: 0, y: 550, width: 2384, height: 920))
            photo.wantsLayer = true
            photo.layer?.backgroundColor = NSColor(srgbRed: 0.36, green: 0.36, blue: 0.36, alpha: 1).cgColor
            desk.first.addSubview(photo)
            for tick in 0..<44 {
                if tick == 24 { photo.isHidden = true }
                try await Task.sleep(for: .milliseconds(160))
                let line = try await desk.sample(config, columns: [100, 1455, 1456, 2560, 3839], row: 1080)
                let expected = tick < 24 ? baseline / 2 : paper
                guard line.prefix(2).allSatisfy({ abs($0 - baseline) <= 2 }),
                      line.suffix(3).allSatisfy({ abs($0 - expected) <= 3 }) else {
                    print("FAIL changed on page turn", tick, line)
                    exit(1)
                }
            }
            print("PASS page turn against display edge")
            return
        }
        if CommandLine.arguments.contains("--edge") {
            // Cropping the capture to the strip changes backdrop sampling
            // and can hide the defect. Measure the full 4K composition.
            config.width = 3840
            config.height = 2160
            for desk in desktops {
                desk.extra.isHidden = true
                desk.first.isHidden = true
                desk.panel.orderFrontRegardless()
            }
            try await Task.sleep(for: .milliseconds(600))
            var baseline = [Int]()
            for desk in desktops {
                let gray = try await desk.sample(config, columns: [100], row: 1080)[0]
                guard (80...105).contains(gray) else { throw Failure.capture }
                baseline.append(gray)
            }
            let left = 1661
            for desk in desktops {
                desk.first.frame = CGRect(x: left, y: 0, width: config.width - left, height: 2024)
                desk.first.isHidden = false
            }
            // The gradient appears only after the exterior is restored.
            // A uniform full-screen shade is not a passing result.
            var settled = [Int](repeating: 0, count: desktops.count)
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(200))
                for (i, desk) in desktops.enumerated() {
                    // A partial cell can leave only the first few pixels
                    // white while the centre and the right edge look fine.
                    let row = try await desk.sample(config, columns: Array(0..<config.width), row: 1080)
                    let reference = row[3500]
                    guard (120...145).contains(reference),
                          row[left...].allSatisfy({ abs($0 - reference) <= 2 }) else {
                        print("Display", i, "reference", reference, "first", row[left],
                              "edge", row.suffix(128).min() ?? -1)
                        exit(1)
                    }
                    let clear = row[..<left].allSatisfy { abs($0 - baseline[i]) <= 2 }
                    settled[i] = clear ? settled[i] + 1 : 0
                }
                if settled.allSatisfy({ $0 >= 3 }) {
                    print("PASS uniform tint through the last 128 pixels on both displays")
                    return
                }
            }
            print("FAIL exterior did not recover on both displays")
            exit(1)
        }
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
