import AppKit
import ScreenCaptureKit

// Exercise a single reproducible failure. Only diagnostic numbers leave this process.
private enum Fixture: String {
    case center, gray, top, bottom, meeting, meetingGray, meetingBlack, letters, document, wake

    // Two arrivals separated by darkness catch failures when rearming the
    // second display. Hold the dark panel still before the first arrival.
    static let wakeSequence = [false, true, true, true, false, false, true, true, true, false]

    func showsPaper(_ tick: Int) -> Bool {
        self != .wake || (tick > 0 && Self.wakeSequence[tick - 1])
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
        if self == .wake {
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
        guard fixture != .wake || tag & 255 <= Fixture.wakeSequence.count else { return }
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
        if fixture == .wake {
            for tick in 1...Fixture.wakeSequence.count {
                board.tick = tick
                board.needsDisplay = true
                let deadline = ContinuousClock.now + .milliseconds(450)
                while reader.results().last?.first != tick && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(4))
                }
                guard reader.results().last?.first == tick else { break }
                // Reproduce the transition seen about one second after
                // the second display last changed, without a redraw timer.
                if tick == 1 { try await Task.sleep(for: .milliseconds(1100)) }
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
