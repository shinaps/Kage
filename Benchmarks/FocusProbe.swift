import AppKit
import ScreenCaptureKit

// Exercise a single reproducible failure. Only diagnostic numbers leave this process.
private enum Fixture: String {
    case center, gray, top, bottom, meeting, meetingGray, meetingBlack, letters, document, motion, layout, gutter, wake

    // Two arrivals separated by darkness catch failures when rearming the
    // second display. Hold the dark panel still before the first arrival.
    static let wakeSequence = [false, true, true, true, false, false, true, true, true, false]

    func showsPaper(_ tick: Int) -> Bool {
        switch self {
        case .wake: tick > 0 && Self.wakeSequence[tick - 1]
        case .motion, .layout, .gutter: tick > 0
        default: true
        }
    }

    static func gap(_ tick: Int) -> Int {
        switch tick {
        case 1: 40
        case 11: 384
        default: 64
        }
    }

    var frameCount: Int? {
        switch self {
        case .wake: Self.wakeSequence.count
        case .motion: Self.insets.count * 2
        case .gutter: 7
        case .layout: 21
        default: nil
        }
    }

    var background: (color: Int, green: Int)? {
        switch self {
        case .meeting: (0x282c35, 43)
        case .meetingGray: (0x5c5c5c, 90)
        case .meetingBlack: (0x141414, 20)
        default: nil
        }
    }

    var photo: CGRect {
        switch self {
        case .top: CGRect(x: 1340, y: 362, width: 1160, height: 400)
        case .bottom: CGRect(x: 1340, y: 1398, width: 1160, height: 400)
        case .gray: CGRect(x: 1320, y: 1020, width: 1200, height: 120)
        default: CGRect(x: 1320, y: 880, width: 1200, height: 400)
        }
    }

    static let insets = [0, 0, 0, 1, 205, 0]

    func movingPage(_ tick: Int) -> CGRect {
        let inset = Self.insets[(tick - 1) % Self.insets.count]
        return CGRect(x: 700 + inset, y: 280, width: 2400 - inset, height: 1600)
    }

    func stripe(_ tick: Int, _ y: Int) -> Range<Int> {
        let start = 700 + (y - 1350) / 2 + 64 * (tick % 3)
        return start..<(start + (tick <= Self.insets.count ? 850 : 1120))
    }

    func measure(tick: Int, _ green: (Int, Int) -> Int) -> [Int] {
        // Calibrated green values in the full-display sRGB recording at
        // brightness 50%, area 5%. Allow the same conversion tolerances
        // as the full-length recordings, independent of this run's output.
        let paper = 139, tolerance = 6
        var errors = 0, first = [-1, -1, 0, 0]
        func check(_ x: Int, _ y: Int, _ expected: Int, _ tolerance: Int) {
            let actual = green(x, y)
            if abs(actual - expected) > tolerance {
                if errors == 0 { first = [x, y, expected, actual] }
                errors += 1
            }
        }
        if self == .wake || self == .document {
            // The ink can pass a paper-only test with no tint. Sample the
            // heading mark and every line, including after dismissal.
            let visible = showsPaper(tick)
            func ink(_ x: Int, _ y: Int) { check(x, y, visible ? 50 : 43, visible ? 4 : 2) }
            ink(1440, 794)
            for i in 0..<8 {
                ink(1530, 894 + 64 * i)
                check(1530, 915 + 64 * i, visible ? 80 : 43, visible ? 5 : 2)
            }
        }
        if self == .layout {
            // Keep independent panes separate even when their projections
            // overlap. A photo with margins is part of a single pane.
            switch tick {
            case 1, 2, 8, 10, 11:
                let gap = Fixture.gap(tick)
                for y in 280..<1880 {
                    check(1919 - gap / 2, y, paper, tolerance)
                    for x in (1920 - gap / 2)..<(1920 + gap / 2) { check(x, y, tick >= 8 ? 153 : (tick == 1 ? 43 : 92), 2) }
                    check(1920 + gap / 2, y, paper, tolerance)
                }
            case 12:
                check(1920, 400, 153, 2)
                check(1920, 1700, paper, tolerance)
            case 14:
                for x in 2640..<3840 { check(x, 400, 153, 2) }
                check(3839, 1700, paper, tolerance)
            case 15:
                for y in 330..<730 {
                    for x in [1376, 1920, 2463] { check(x, y, 42, 5) }
                }
                check(1920, 1080, paper, tolerance)
            case 16:
                for y in 1842..<1845 {
                    for x in 96..<2688 { check(x, y, paper, tolerance) }
                }
            case 18:
                for y in 810..<1350 {
                    for x in 1440..<2400 { check(x, y, 166, 2) }
                }
                check(1920, 400, paper, tolerance)
                check(1920, 1500, paper, tolerance)
            case 19:
                for y in 330..<730 {
                    for x in [1568, 1920, 2271] { check(x, y, 88, 4) }
                }
            case 21:
                // Both sides stop together between independent narrow panes.
                // A badge breaks just one side of the upper pane.
                for y in 160..<2000 {
                    let gap = (1060..<1100).contains(y)
                    for x in 1792..<2048 {
                        let badge = x >= 2002 && x < 2039 && (240..<277).contains(y)
                        check(x, y, gap ? 43 : (badge ? 42 : paper), gap ? 2 : tolerance)
                    }
                }
            case 20:
                // A feed keeps its outline when a second photo is cropped
                // by the bottom of the viewport. Sample all rows, including
                // the margins, photo and a colored note crossing one edge.
                for y in 230..<1930 {
                    check(1528, y, 43, 2)
                    check(2311, y, y >= 1882 ? 164 : 43, 3)
                    for x in [1529, 1545, 1920, 2280, 2310] {
                        let photo = (1545..<2295).contains(x) && ((533..<1284).contains(y) || y >= 1608)
                        let note = y >= 1882 && x >= 2240
                        check(x, y, note ? 87 : (photo ? 42 : paper), tolerance)
                    }
                }
            case 13, 17:
                let half = tick == 13 ? 600 : 480
                for y in 1100..<2040 {
                    for x in (1920 - half)..<(1920 + half) { check(x, y, 166, 2) }
                }
                check(1920, 400, paper, tolerance)
                check(720, 1700, paper, tolerance)
            case 3, 4, 7, 9:
                let pane = tick == 4 ? 1320..<2520 : 2768..<3600
                if tick == 9 {
                    for y in 160..<1920 {
                        let edge = max(160, 224 + (y - 1350) / 2)
                        check(edge, y, 42, 5)
                        check(edge + 64, y, 42, 5)
                    }
                }
                for y in (tick == 4 ? 1100 : 656)..<1920 {
                    for x in pane { check(x, y, 43, 2) }
                }
                check(pane.lowerBound + 400, 400, tick == 7 ? 153 : paper, tolerance)
                check(tick == 9 ? 2010 : 720, 1560, paper, tolerance)
            default:
                let margin = tick == 5 ? 64 : 32
                for y in 330..<1830 {
                    check(1312, y, paper, tolerance)
                    check(2527, y, paper, tolerance)
                    for x in [1312 + margin, 1920, 2527 - margin] {
                        if (680..<1480).contains(y) { check(x, y, 42, 5) }
                        else { check(x, y, paper, tolerance) }
                    }
                }
            }
        } else if self == .gutter {
            let top = 480 + tick % 7 * 16
            for y in 200..<1960 {
                let outside = (top..<(top + 1080)).contains(y)
                for x in [720, 1140, 1920, 2700, 3119] {
                    check(x, y, outside ? 43 : paper, outside ? 2 : tolerance)
                }
                // A bright button sits beside the page. It must not
                // become a new side or extend the page across the gap.
                check(672, y, (300..<340).contains(y) ? 255 : 43, 2)
                check(719, y, 43, 2)
                check(3120, y, 43, 2)
            }
        } else if self == .motion {
            let frame = movingPage(tick)
            let left = Int(frame.minX), right = Int(frame.maxX)
            // The same dark fill moves onto and away from the edge.
            // Check both colours and the first background pixel on all sides.
            for y in 280..<1880 {
                let band = stripe(tick, y)
                for x in left..<right {
                    if band.contains(x) { check(x, y, 42, 5) }
                    else { check(x, y, paper, tolerance) }
                }
                check(left - 1, y, 43, 2)
                check(right, y, 43, 2)
            }
            for x in left..<right {
                check(x, 279, 43, 2)
                check(x, 1880, 43, 2)
            }
        } else if self == .wake {
            // On arrival the adjacent background must stay dark-mode gray
            // while the edge and ink are already shaded in the same frame.
            let visible = showsPaper(tick)
            for (x, y) in [(1319, 1100), (2520, 1100), (1920, 729), (1920, 1430)] {
                check(x, y, 43, 2)
            }
            for (x, y) in [(1320, 1100), (2519, 1100), (1920, 730), (1920, 1429)] {
                check(x, y, visible ? paper : 43, visible ? tolerance : 2)
            }
        } else if self == .letters {
            // Identical headings near and far from the page must match
            // while moving. Verify that the text itself was presented.
            var heading = false
            for x in 950..<2890 {
                check(x, 640, paper, tolerance)
                check(x, 1439, paper, tolerance)
                for dy in 0..<82 {
                    if green(x, 108 + dy) > 240 { heading = true }
                    check(x, 558 + dy, green(x, 108 + dy), 2)
                    check(x, 1440 + dy, green(x, 1940 + dy), 2)
                }
            }
            if !heading { return [1, -1, -1, 255, 0] }
        } else if self == .document {
            for x in 1320..<2520 {
                check(x, 729, 43, 2)
                check(x, 730, paper, tolerance)
                check(x, 1429, paper, tolerance)
                check(x, 1430, 43, 2)
            }
            for y in 730..<1430 {
                check(1319, y, 43, 2)
                check(1320, y, paper, tolerance)
                check(2519, y, paper, tolerance)
                check(2520, y, 43, 2)
                // Ink may legitimately be darker than the page. Fail any
                // bright hole, including a single pixel between letters.
                for x in 1320..<2520 where green(x, y) > paper + tolerance {
                    check(x, y, paper, tolerance)
                }
            }
        } else if let background {
            for x in [120, 1180, 2600, 3600] { check(x, 1340, paper, tolerance) }
            for y in [440, 800, 1040] { check(1920, y, paper, tolerance) }
            for y in [1170, 1320, 1470, 1630, 1800] {
                for x in 1320..<2520 { check(x, y, background.green, 3) }
            }
        } else {
            // Calibrate the small reference patch against shaded gray
            // (0x4d) or black (0x11) so two unshaded samples cannot pass.
            // Identical fills on the same frame must agree to one code.
            let reference = green(1364, 818)
            if !(self == .gray ? 37...48 : 4...10).contains(reference) {
                check(1364, 818, self == .gray ? 42 : 7, 0)
            }
            let inset = photo
            for y in 330..<1830 {
                for x in [1320, 1321, 1328, 1339, 1920, 2500, 2511, 2518, 2519] {
                    if inset.contains(CGPoint(x: x, y: y)) { check(x, y, reference, 1) }
                    else { check(x, y, paper, tolerance) }
                }
                check(1319, y, 43, 2)
                check(2520, y, 43, 2)
            }
        }
        return [errors] + first
    }
}

private final class Board: NSView {
    override var isFlipped: Bool { true }
    var fixture = Fixture.center
    var tick = 0

    override func draw(_ dirtyRect: NSRect) {
        func fill(_ frame: CGRect, _ color: Int) {
            NSColor(srgbRed: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255,
                    blue: CGFloat(color & 255) / 255, alpha: 1).setFill()
            frame.fill()
        }
        func text(_ value: String, _ x: Int, _ y: Int, _ size: CGFloat, _ color: NSColor) {
            (value as NSString).draw(at: CGPoint(x: x, y: y),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold),
                                                     .foregroundColor: color])
        }
        if !fixture.showsPaper(tick) {
            fill(bounds, 0x282c35)
        } else if fixture == .layout {
            let background = tick == 2 ? 0x5c5c5c : 0x282c35
            fill(bounds, background)
            switch tick {
            case 1, 2, 8, 10, 11:
                let gap = Fixture.gap(tick)
                fill(CGRect(x: 720, y: 280, width: 2400, height: 1600), 0xffffff)
                if tick >= 10 {
                    // Independent pages can both contain moving artwork.
                    for y in 280..<1880 {
                        for x in [760, 2192] {
                            fill(CGRect(x: x + 2 * (y - 280) / 5, y: y, width: 240, height: 1), 0x4d4d4d)
                        }
                    }
                }
                fill(CGRect(x: 1920 - gap / 2, y: 280, width: gap, height: 1600), tick >= 8 ? 0x999999 : background)
            case 3, 7, 9:
                fill(CGRect(x: 160, y: 160, width: 2400, height: 1760), 0xffffff)
                if tick == 9 {
                    // Moving content in the large pane must not dim
                    // the empty space beneath its smaller neighbour.
                    for y in 160..<1920 {
                        let x = max(160, 224 + (y - 1350) / 2)
                        let end = 1074 + (y - 1350) / 2
                        fill(CGRect(x: x, y: y, width: end - x, height: 1), 0x4d4d4d)
                    }
                }
                fill(CGRect(x: 2768, y: 176, width: 832, height: 480), tick == 7 ? 0x999999 : 0xffffff)
            case 12:
                fill(CGRect(x: 1320, y: 280, width: 1200, height: 400), 0x999999)
                fill(CGRect(x: 720, y: 1600, width: 2400, height: 280), 0xffffff)
            case 14:
                fill(CGRect(x: 2640, y: 280, width: 1200, height: 400), 0x999999)
                fill(CGRect(x: 1440, y: 1600, width: 2400, height: 280), 0xffffff)
            case 15:
                fill(CGRect(x: 1312, y: 330, width: 1216, height: 1500), 0xffffff)
                fill(CGRect(x: 1376, y: 330, width: 1088, height: 400), 0x4d4d4d)
            case 16:
                fill(CGRect(x: 96, y: 302, width: 2880, height: 1440), 0xffffff)
                fill(CGRect(x: 96, y: 1842, width: 2592, height: 3), 0xffffff)
            case 18:
                for (x, y) in [(1440, 230), (1440, 1390), (440, 810), (2440, 810)] {
                    fill(CGRect(x: x, y: y, width: 960, height: 540), 0xffffff)
                }
                fill(CGRect(x: 1440, y: 810, width: 960, height: 540), 0xa6a6a6)
            case 19:
                fill(CGRect(x: 1312, y: 330, width: 1216, height: 1500), 0xffffff)
                fill(CGRect(x: 1568, y: 330, width: 704, height: 400), 0xa6a6a6)
            case 21:
                for y in [160, 1100] {
                    fill(CGRect(x: 1792, y: y, width: 256, height: 900), 0xffffff)
                }
                fill(CGRect(x: 2002, y: 240, width: 37, height: 37), 0x4d4d4d)
            case 20:
                fill(CGRect(x: 1529, y: 230, width: 782, height: 1700), 0xffffff)
                fill(CGRect(x: 1545, y: 533, width: 750, height: 751), 0x4d4d4d)
                fill(CGRect(x: 1545, y: 1608, width: 750, height: 322), 0x4d4d4d)
                fill(CGRect(x: 2240, y: 1882, width: 180, height: 48), 0xf5a453)
            case 4, 13, 17:
                let width = tick == 17 ? 960 : 1200
                let left = 1920 - width / 2
                if tick != 4 { fill(CGRect(x: left, y: 1100, width: width, height: 940), 0xa6a6a6) }
                for (x, y) in [(left, 120), (left - width - 40, 1100), (left + width + 40, 1100)] {
                    fill(CGRect(x: x, y: y, width: width, height: 940), 0xffffff)
                }
            default:
                let margin = tick == 5 ? 64 : 32
                fill(CGRect(x: 1312, y: 330, width: 1216, height: 1500), 0xffffff)
                fill(CGRect(x: 1312 + margin, y: 680, width: 1216 - 2 * margin, height: 800), 0x4d4d4d)
            }
        } else if fixture == .gutter {
            let top = 480 + tick % 7 * 16
            fill(bounds, 0x282c35)
            fill(CGRect(x: 720, y: 200, width: 2400, height: 1760), 0xffffff)
            fill(CGRect(x: 720, y: top, width: 2400, height: 1080), 0x282c35)
            fill(CGRect(x: 652, y: 300, width: 40, height: 40), 0xffffff)
        } else if fixture == .motion {
            fill(bounds, 0x282c35)
            let page = fixture.movingPage(tick)
            fill(page, 0xffffff)
            for y in 280..<1880 {
                let band = fixture.stripe(tick, y)
                let segment = CGRect(x: band.lowerBound, y: y, width: band.count, height: 1)
                fill(page.intersection(segment), 0x4d4d4d)
            }
        } else if fixture == .letters {
            fill(bounds, 0x111111)
            let dx = Int(485 * sin(Double(tick) * 1.37))
            let gap = [1, 3, 5][tick % 3]
            for top in [640, 190] {
                text("New document  /  共有資料の確認  www.example.org", 1530 + dx, top - gap - 19, 16, .white)
            }
            for bottom in [1440, 1940] {
                text("Summary    送信する    AaBbCc    HTTPS", 1530 - dx, bottom + gap, 16, .white)
            }
            fill(CGRect(x: 950, y: 640, width: 1940, height: 800), 0xffffff)
            for k in 0..<8 {
                text("Design notes  /  資料の共有  /  The quick brown fox", 1530 + dx, 680 + k * 86, 26, .black)
            }
        } else if fixture == .document || fixture == .wake {
            fill(bounds, 0x282c35)
            fill(CGRect(x: 1320, y: 730, width: 1200, height: 700), 0xffffff)
            fill(CGRect(x: 1416, y: 782, width: 72, height: 26), 0x646464)
            text("Studio      /      Weekly brief", 1518, 776, 32, .black)
            fill(CGRect(x: 1416, y: 848, width: 1008, height: 3), 0x414753)
            for i in 0..<8 {
                fill(CGRect(x: 1416, y: 890 + i * 64, width: 994 - i % 3 * 60, height: 9), 0x646464)
                fill(CGRect(x: 1416, y: 912 + i * 64, width: 500, height: 7), 0x9699a0)
            }
        } else if let background = fixture.background {
            fill(bounds, 0x5c5c5c)
            fill(CGRect(x: 80, y: 350, width: 3700, height: 1530), background.color)
            for (x, y) in [(80, 1132), (2560, 1132), (1320, 416)] {
                fill(CGRect(x: x, y: y, width: 1200, height: 676), 0xffffff)
            }
        } else {
            fill(bounds, 0x282c35)
            fill(CGRect(x: 1320, y: 330, width: 1200, height: 1500), 0xffffff)
            let color = fixture == .gray ? 0x4d4d4d : 0x111111
            fill(fixture.photo, color)
            fill(CGRect(x: 1361, y: 815, width: 7, height: 7), color)
        }
        // Reject desktop frames, stale samples and duplicate callbacks.
        for bit in 0..<16 {
            fill(CGRect(x: 48, y: 120 + bit * 8, width: 8, height: 8),
                 ((0xa500 | tick) >> bit) & 1 == 1 ? 0xffffff : 0)
        }
    }
}

private final class Reader: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "jp.shinaps.Kage.fixture")
    let fixture: Fixture
    private var last = 0
    private var rows = [[Int]]()

    init(_ fixture: Fixture) { self.fixture = fixture }

    func results() -> [[Int]] { queue.sync { rows } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              info.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              let image = sample.imageBuffer, CVPixelBufferGetWidth(image) == 3840,
              CVPixelBufferGetHeight(image) == 2160, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return }
        let pitch = CVPixelBufferGetBytesPerRow(image)
        func green(_ x: Int, _ y: Int) -> Int { Int(pixels[y * pitch + x * 4 + 1]) }
        var tag = 0
        for bit in 0..<16 {
            let v = green(51, 123 + bit * 8)
            // Even a double tint must leave the arrival identifiable.
            // The constant high byte separates the fixture from the desktop.
            if v > 120 || (fixture == .wake && last > 0 && v > 5) { tag |= 1 << bit }
            else if v > 5 { return }
        }
        if fixture == .wake && last > 0 && tag >> 8 != 0xa5 {
            // A flash or blackout after the first marker makes the arrival
            // unobservable. Do not substitute a later frame with the same ID.
            last = Int.max
            return
        }
        guard tag >> 8 == 0xa5, tag & 255 > last else { return }
        if let count = fixture.frameCount, tag & 255 > count { return }
        last = tag & 255
        rows.append([last] + fixture.measure(tick: last, green))
    }
}

@main @MainActor enum FocusProbe {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let fixture = Fixture(rawValue: CommandLine.arguments.last ?? ""),
              let screen = fixture == .wake ? NSScreen.screens.dropFirst().first : NSScreen.screens.first,
              let target = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
              (target == CGMainDisplayID()) == (fixture != .wake),
              let display = content.displays.first(where: { $0.displayID == target }),
              display.width == 3840, display.height == 2160, screen.backingScaleFactor == 1
        else { throw CocoaError(.featureUnsupported) }
        let rect = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let board = Board(frame: rect)
        board.fixture = fixture
        board.wantsLayer = true
        panel.contentView = board
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.minimumFrameInterval = .zero
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
        let reader = Reader(fixture)
        try stream.addStreamOutput(reader, type: .screen, sampleHandlerQueue: reader.queue)
        try await stream.startCapture()
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        if let count = fixture.frameCount {
            // Every move, including the one-pixel resize, has to be observed.
            for tick in 1...count {
                board.tick = tick
                board.needsDisplay = true
                let deadline = ContinuousClock.now + .milliseconds(450)
                while reader.results().last?.first != tick && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(4))
                }
                guard reader.results().last?.first == tick else { break }
                // Reproduce the transition seen about one second after
                // the second display last changed, without a redraw timer.
                if fixture == .wake && tick == 1 { try await Task.sleep(for: .milliseconds(1100)) }
            }
        } else {
            for tick in 1...48 {
                board.tick = tick
                board.needsDisplay = true
                try await Task.sleep(for: .milliseconds(17))
                // A mismatch is final. A slow, broken compositor can
                // otherwise spend seconds repeating the same bad frame.
                let rows = reader.results()
                if rows.count >= 6 || rows.contains(where: { $0[1] > 0 }) { break }
            }
        }
        try await stream.stopCapture()
        print(String(decoding: try JSONEncoder().encode(reader.results()), as: UTF8.self))
    }
}
