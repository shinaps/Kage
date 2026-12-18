import AppKit
import ScreenCaptureKit

// The expected mask is one rectangle, independent of the marks drawn
// across it. Move both axes through every phase of a 16-pixel cell.
private struct Portrait {
    let page: CGRect
    var marks: [(rect: CGRect, color: Int)] = []

    init(_ tick: Int) {
        let phase = tick - 1
        let x = 1510 + phase, y = 210 + phase * 7 % 16
        let width = 750 + (phase % 3) * 32
        page = CGRect(x: x, y: y, width: width, height: 1700)
        func mark(_ left: Int, _ top: Int, _ w: Int, _ h: Int, _ color: Int = 0x4d4d4d) {
            marks.append((CGRect(x: x + left, y: y + top, width: w, height: h), color))
        }
        // A one-pixel antialiased gray border is outside the paper.
        mark(0, -1, width, 1, 0xa4a4a4)
        let inset = 16 + phase % 3 * 4
        let cols = phase % 4
        if cols > 0 {
            let tile = (width - inset * 2 - (cols - 1) * 4) / cols
            for col in 0..<cols {
                for top in stride(from: 440 + phase * 9, to: 1700, by: 338) {
                    let left = inset + col * (tile + 4)
                    mark(left, top, tile, min(334, 1700 - top))
                    if top < 1500 { mark(left + 24, top + 32, 72, 120, 0xffffff) }
                }
            }
        } else {
            mark(52, 524, 180, 180)
            mark(40, 900, width - 80, 104)
        }
        // A badge, a note straddling the edge and a pair of opposed
        // callouts can interrupt either margin for more than 38 pixels.
        mark(width - 68, 150, 36, 42)
        mark(width - 14, 146, 146, 54)
        mark(-128, 366, 168, 48)
        if cols == 0 { mark(width - 144, 366, 264, 48) }
        mark(width - 184, 1560, 316, 48, 0xf5a453)
    }

    func measure(_ check: (Int, Int, Int, Int) -> Void) {
        let area = page.insetBy(dx: -144, dy: -40)
        let width = Int(area.width)
        var reference = [UInt8](repeating: 43, count: width * Int(area.height))
        func inside(_ x: Int, _ y: Int) -> Bool {
            x >= Int(page.minX) && x < Int(page.maxX) && y >= Int(page.minY) && y < Int(page.maxY)
        }
        for (rect, color) in [(page, 0xffffff)] + marks {
            let shaded: UInt8 = color == 0xffffff ? 139 : (color == 0xf5a453 ? 87 : 42)
            let raw = UInt8((color >> 8) & 255)
            for y in Int(rect.minY)..<Int(rect.maxY) {
                let start = (y - Int(area.minY)) * width - Int(area.minX)
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    reference[start + x] = inside(x, y) ? shaded : raw
                }
            }
        }
        for (i, expected) in reference.enumerated() {
            let x = Int(area.minX) + i % width, y = Int(area.minY) + i / width
            check(x, y, Int(expected), inside(x, y) ? 6 : (expected == 43 ? 2 : 3))
        }
    }
}

// A 16 px paper margin can straddle two cells. The adjacent gray
// participants also have paper above and below, so column evidence
// alone cannot keep them clear when recovering a partial cell.
private struct Rails {
    let page: CGRect
    let participants: [CGRect]
    var photo: CGRect { page.insetBy(dx: 16, dy: 260) }

    init(_ tick: Int) {
        let phase = tick - 1
        let sheet = CGRect(x: 1312 + phase, y: 733 + phase, width: 1200, height: 700)
        page = sheet
        participants = [-1000, 1240].map {
            CGRect(x: sheet.minX + CGFloat($0), y: sheet.minY, width: 960, height: sheet.height)
        }
    }
}

// Exercise a single reproducible failure. Only diagnostic numbers leave this process.
private enum Fixture: String {
    case center, gray, top, bottom, meeting, meetingGray, meetingBlack, letters, document, motion, bands, darkBands, grayBands, compactBands, layout, panels, widths, rails, gutter, portrait, wake

    // Two arrivals separated by darkness catch failures when rearming the
    // second display. Hold the dark panel still before the first arrival.
    static let wakeSequence = [false, true, true, true, false, false, true, true, true, false]

    func showsPaper(_ tick: Int) -> Bool {
        switch self {
        case .wake: tick > 0 && Self.wakeSequence[tick - 1]
        case .motion, .bands, .darkBands, .grayBands, .compactBands, .layout, .panels, .widths, .rails, .gutter, .portrait: tick > 0
        default: true
        }
    }

    // Keep the original 21 layouts independently runnable. All probes
    // emit tags starting at one so skipped frames are always detected.
    func layoutNumber(_ tick: Int) -> Int {
        switch self {
        case .panels: tick + 21
        case .widths: tick + 40
        default: tick
        }
    }

    static func gap(_ tick: Int) -> Int {
        switch tick {
        case 1: 40
        case 11: 384
        default: 64
        }
    }

    // Vary margins independently of height and the neighbouring pages.
    // A narrow photo can sit on a page too short to prove long edges.
    static func framedPhoto(_ tick: Int) -> (page: CGRect, photo: CGRect) {
        switch tick {
        case 60...63:
            // Keep the inset narrow enough that row evidence must
            // cross the whole photo before reaching the other margin.
            let width = [1450, 1536, 1620, 1730][tick - 60]
            let height = tick < 62 ? 1000 : 720
            let page = CGRect(x: 1920 - width / 2, y: 1080 - height / 2, width: width, height: height)
            return (page, page.insetBy(dx: 20, dy: CGFloat(height / 2 - 60)))
        case 41...59:
            // Grow the photo while holding both margins fixed. The two
            // ways of recognising a page must overlap across this range.
            let width = 1280 + (tick - 41) * 32
            let page = CGRect(x: 1920 - width / 2, y: 160, width: width, height: 1840)
            return (page, page.insetBy(dx: 336, dy: 520))
        case 27:
            let page = CGRect(x: 1280, y: 810, width: 1280, height: 540)
            return (page, page.insetBy(dx: 384, dy: 78))
        case 28, 37, 38:
            let page = CGRect(x: 1056, y: 160, width: 1728, height: 1840)
            let margin: CGFloat = tick == 28 ? 384 : (tick == 37 ? 336 : 0)
            return (page, page.insetBy(dx: margin, dy: 520))
        case 29:
            let page = CGRect(x: 1312, y: 330, width: 1216, height: 1500)
            return (page, page.insetBy(dx: 64, dy: 350))
        case 33:
            let page = CGRect(x: 1328, y: 810, width: 1184, height: 540)
            return (page, page.insetBy(dx: 352, dy: 78))
        case 34:
            let page = CGRect(x: 1320, y: 720, width: 1200, height: 720)
            return (page, page.insetBy(dx: 384, dy: 168))
        default:
            let page = CGRect(x: 1552, y: 808, width: 736, height: 544)
            return (page, page.insetBy(dx: 160, dy: 80))
        }
    }

    static func participantWidth(_ tick: Int) -> Int {
        switch tick {
        case 23, 25, 26, 31, 39: 720
        case 35, 36: 1280
        default: 960
        }
    }

    var frameCount: Int? {
        switch self {
        case .wake: Self.wakeSequence.count
        case .motion: Self.insets.count * 2
        case .bands, .grayBands, .compactBands: Self.bandShapes.count * Self.offsets.count
        case .darkBands: Self.bandShapes.count * Self.offsets.count + 1
        case .gutter: 9
        case .layout: 21
        case .panels: 19
        case .widths: 23
        case .portrait, .rails: 16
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

    // Hold all four edges still. A wider band can leave a large, stepped
    // hole even when every resize in the motion sequence is correct.
    static let bandShapes: [(slope: Int, width: Int)] = [
        (2, 850), (2, 1280), (3, 1000), (4, 1120), (8, 960), (2, 1450)
    ]
    static let offsets = [0, 1, 8, 64, 160, 320]

    // Check the interior of the same rectangle across both scales and
    // luminances. The final dark frame is a full-bleed photo with no rails.
    var hasArtwork: Bool { self == .motion || self == .bands || self == .darkBands || self == .grayBands || self == .compactBands }

    func movingPage(_ tick: Int) -> CGRect {
        if self == .compactBands { return CGRect(x: 700, y: 280, width: 1200, height: 800) }
        if self == .darkBands && tick == frameCount { return Self.framedPhoto(38).0 }
        if self != .motion { return CGRect(x: 700, y: 280, width: 2400, height: 1600) }
        let inset = Self.insets[(tick - 1) % Self.insets.count]
        return CGRect(x: 700 + inset, y: 280, width: 2400 - inset, height: 1600)
    }

    func stripe(_ tick: Int, _ y: Int) -> Range<Int> {
        if self == .darkBands && tick == frameCount {
            let photo = Self.framedPhoto(38).1
            return (Int(photo.minY)..<Int(photo.maxY)).contains(y) ? Int(photo.minX)..<Int(photo.maxX) : 0..<0
        }
        if self != .motion {
            let (index, phase) = (tick - 1).quotientAndRemainder(dividingBy: Self.offsets.count)
            let shape = Self.bandShapes[index]
            let scale = self == .compactBands ? 2 : 1
            let origin = 280 + 1070 / scale
            let start = 700 + (Self.offsets[phase] + scale - 1) / scale + (y - origin) / shape.slope
            return start..<(start + shape.width / scale)
        }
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
        if self == .portrait {
            Portrait(tick).measure(check)
        } else if self == .rails {
            let scene = Rails(tick)
            let page = scene.page, photo = scene.photo
            for y in Int(page.minY)..<Int(page.maxY) {
                for x in Int(page.minX)..<Int(page.maxX) {
                    check(x, y, photo.contains(CGPoint(x: x, y: y)) ? 42 : paper, tolerance)
                }
                for dx in 0..<40 {
                    check(Int(page.minX) - 1 - dx, y, 43, 2)
                    check(Int(page.maxX) + dx, y, 43, 2)
                }
                for tile in scene.participants {
                    for x in Int(tile.minX)..<Int(tile.maxX) { check(x, y, 166, 2) }
                }
            }
        } else if self == .layout || self == .panels || self == .widths {
            let tick = self.layoutNumber(tick)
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
            case 27...30, 33, 34, 37, 38, 41...63:
                let (page, photo) = Self.framedPhoto(tick)
                for y in Int(page.minY)..<Int(page.maxY) {
                    for x in Int(page.minX)..<Int(page.maxX) {
                        let inside = photo.contains(CGPoint(x: x, y: y))
                        if inside && tick >= 60 { check(x, y, 7, 4) }
                        else { check(x, y, inside ? 42 : paper, tolerance) }
                    }
                    check(Int(page.minX) - 1, y, 43, 2)
                    check(Int(page.maxX), y, 43, 2)
                }
            case 24:
                for y in 240..<1920 {
                    for x in 1568..<2272 {
                        let photo = (1648..<2192).contains(x) && (664..<1496).contains(y)
                        check(x, y, photo ? 42 : paper, tolerance)
                    }
                    for x in [1424, 1567, 2272, 2415] { check(x, y, 43, 2) }
                    for x in [1423, 2416] { check(x, y, paper, tolerance) }
                }
            case 18, 22, 23, 25, 26, 31, 32, 35, 36, 39, 40:
                let half = tick == 18 ? 270 : 360
                let width = Fixture.participantWidth(tick)
                for y in (1080 - half)..<(1080 + half) {
                    for x in (1920 - width / 2)..<(1920 + width / 2) { check(x, y, 166, 2) }
                    // A full-height stripe may be a separate pane. Check
                    // photograph coverage when paper encloses the stripe.
                    if tick == 26 || tick == 31 {
                        let photoWidth = tick == 31 ? 512 : 224
                        for start in [1152 - photoWidth, 2688] {
                            for x in start..<(start + photoWidth) {
                                check(x, y, (784..<1376).contains(y) ? 42 : paper, tolerance)
                            }
                        }
                    }
                    if tick >= 25 {
                        for x in [1919 - width / 2 - 40, 1920 + width / 2 + 40] { check(x, y, paper, tolerance) }
                    }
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
        } else if self == .gutter && tick == 9 {
            for y in 950..<1950 {
                let gap = (1350..<1430).contains(y)
                for x in 1180..<2580 {
                    check(x, y, gap ? 43 : paper, gap ? 2 : tolerance)
                }
            }
        } else if self == .gutter && tick == 8 {
            for y in 280..<1880 {
                let gap = (1060..<1100).contains(y)
                for x in 1320..<2520 {
                    check(x, y, gap ? 153 : paper, gap ? 2 : tolerance)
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
        } else if hasArtwork {
            let outside = self == .grayBands ? 153 : 43
            let frame = movingPage(tick)
            let left = Int(frame.minX), right = Int(frame.maxX)
            // The same dark fill moves onto and away from the edge.
            // Check both colours and the first background pixel on all sides.
            for y in Int(frame.minY)..<Int(frame.maxY) {
                let band = stripe(tick, y)
                for x in left..<right {
                    if band.contains(x) { check(x, y, self == .darkBands ? 7 : 42, self == .darkBands ? 4 : 5) }
                    else { check(x, y, paper, tolerance) }
                }
                check(left - 1, y, outside, 2)
                check(right, y, outside, 2)
            }
            for x in left..<right {
                check(x, Int(frame.minY) - 1, outside, 2)
                check(x, Int(frame.maxY), outside, 2)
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
        } else if fixture == .portrait {
            fill(bounds, 0x282c35)
            if tick.isMultiple(of: 2) {
                fill(CGRect(x: 100, y: 120, width: 1200, height: 1600), 0xffffff)
            }
            let portrait = Portrait(tick)
            fill(portrait.page, 0xffffff)
            for mark in portrait.marks { fill(mark.rect, mark.color) }
        } else if fixture == .rails {
            let scene = Rails(tick)
            fill(bounds, 0x282c35)
            fill(scene.page, 0xffffff)
            fill(scene.photo, 0x4d4d4d)
            for tile in scene.participants {
                fill(tile, 0xa6a6a6)
                for y in [tile.minY - 540, tile.maxY + 40] {
                    fill(CGRect(x: tile.minX, y: y, width: tile.width, height: 500), 0xffffff)
                }
            }
        } else if fixture == .layout || fixture == .panels || fixture == .widths {
            let tick = fixture.layoutNumber(tick)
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
            case 27...30, 33, 34, 37, 38, 41...63:
                let (page, photo) = Fixture.framedPhoto(tick)
                if tick == 29 {
                    for x in [64, 2880] {
                        fill(CGRect(x: x, y: 330, width: 896, height: 1500), 0xffffff)
                    }
                } else if tick == 30 {
                    fill(CGRect(x: 96, y: 80, width: 1024, height: 500), 0xffffff)
                }
                fill(page, 0xffffff)
                fill(photo, tick >= 60 ? 0x111111 : 0x4d4d4d)
            case 24:
                // A separate page beyond the photograph must not cancel
                // the inward-facing margin of the center document.
                for x in [464, 2416] {
                    fill(CGRect(x: x, y: 240, width: 960, height: 1680), 0xffffff)
                }
                fill(CGRect(x: 1568, y: 240, width: 704, height: 1680), 0xffffff)
                fill(CGRect(x: 1648, y: 664, width: 544, height: 832), 0x4d4d4d)
            case 18, 22, 23, 25, 26, 31, 32, 35, 36, 39, 40:
                // Keep the gutter constant as the middle participant grows.
                let half = tick == 18 ? 270 : 360
                let width = Fixture.participantWidth(tick)
                let left = 1920 - width / 2
                let outer = tick == 18 ? 540 : 590
                for y in [1040 - half - outer, 1120 + half] {
                    // Wider slides can put white corners on every side
                    // of the participant while still leaving a gutter.
                    let topWidth = tick == 39 ? 1200 : width
                    fill(CGRect(x: 1920 - topWidth / 2, y: y, width: topWidth, height: outer), 0xffffff)
                    if tick == 40 {
                        for x in [left - 1000, left + width + 40] {
                            fill(CGRect(x: x, y: y, width: 960, height: outer), 0xffffff)
                        }
                    }
                }
                let slide = tick == 31 ? 1280 : ([32, 36].contains(tick) ? 384 : 960)
                for x in [left - slide - 40, left + width + 40] {
                    fill(CGRect(x: x, y: 1080 - half, width: slide, height: 2 * half), 0xffffff)
                }
                fill(CGRect(x: left, y: 1080 - half, width: width, height: 2 * half), 0xa6a6a6)
                if tick == 25 || tick == 26 || tick == 31 {
                    let inset = tick == 25 ? 0 : 64
                    let photoWidth = tick == 31 ? 512 : 224
                    for x in [1152 - photoWidth, 2688] {
                        fill(CGRect(x: x, y: 720 + inset, width: photoWidth, height: 720 - 2 * inset), 0x4d4d4d)
                    }
                }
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
        } else if fixture == .gutter && tick == 9 {
            // The edge of the meeting window must not count as the
            // edge of a photograph between two independent slides.
            fill(bounds, 0x171717)
            fill(CGRect(x: 1080, y: 850, width: 1600, height: 1200), 0x282c35)
            fill(CGRect(x: 1180, y: 950, width: 1400, height: 400), 0xffffff)
            fill(CGRect(x: 1180, y: 1430, width: 1400, height: 520), 0xffffff)
        } else if fixture == .gutter && tick == 8 {
            fill(bounds, 0x999999)
            for top in [280, 1100] {
                fill(CGRect(x: 1320, y: top, width: 1200, height: 780), 0xffffff)
            }
        } else if fixture == .gutter {
            let top = 480 + tick % 7 * 16
            fill(bounds, 0x282c35)
            fill(CGRect(x: 720, y: 200, width: 2400, height: 1760), 0xffffff)
            fill(CGRect(x: 720, y: top, width: 2400, height: 1080), 0x282c35)
            fill(CGRect(x: 652, y: 300, width: 40, height: 40), 0xffffff)
        } else if fixture.hasArtwork {
            fill(bounds, fixture == .grayBands ? 0x999999 : 0x282c35)
            let page = fixture.movingPage(tick)
            fill(page, 0xffffff)
            for y in Int(page.minY)..<Int(page.maxY) {
                let band = fixture.stripe(tick, y)
                let segment = CGRect(x: band.lowerBound, y: y, width: band.count, height: 1)
                if !band.isEmpty { fill(page.intersection(segment), fixture == .darkBands ? 0x111111 : 0x4d4d4d) }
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
