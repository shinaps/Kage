import Foundation
import SwiftUI

@main
enum CoverageTests {
    @MainActor
    static func checkBrightness() {
        var strength = 15
        let control = BrightnessSlider(title: "テスト", strength: Binding(
            get: { strength }, set: { strength = $0 }))
        precondition(control.brightness == 85)
        for value in 30...100 {
            control.brightness = Double(value)
            precondition(strength == 100 - value && control.brightness == Double(value))
        }
    }

    static func checkUniform() {
        var detector = Detector()
        func strip(_ rows: Int) -> Coverage {
            detector.segment((0..<10000).map { $0 < 100 * rows ? 255 : 28 }, width: 100, height: 100)
        }
        var previous = false
        for (rows, expected) in [(9, false), (10, true), (100, true), (9, true), (8, true), (7, false), (9, false)] {
            let field = strip(rows)
            previous = field.needsUniformShade(previous: previous)
            precondition(previous == expected && strip(rows).paperTiles == rows * 100)
        }
        // Edge brightness can change with identical component labels.
        // Never carry a past coverage decision into the next sample.
        var sampled = Detector()
        for (rows, previous) in [(10, false), (8, true)] {
            let pixels = (0..<10000).map { $0 < 100 * rows - 10 ? UInt8(255) : 90 }
            let base = sampled.segment(pixels, width: 100, height: 100)
            precondition(!base.needsUniformShade(previous: previous))
            for value: UInt8 in [150, 90, 150, 90] {
                var mixed = pixels
                for i in (rows * 100)..<(rows * 100 + 50) { mixed[i] = value }
                let field = sampled.segment(mixed, width: 100, height: 100)
                precondition(field.paperTiles == base.paperTiles)
                precondition(field.needsUniformShade(previous: previous) == (value == 150))
            }
        }
        // A 72 × 45 sheet shifted into a physical display corner.
        // Neither outer edge has a reference pixel beyond the screen.
        for inset in 5...11 {
            for x0 in [0, 167] {
                for y0 in [0, 89] {
                    var corner = [UInt8](repeating: 29, count: 240 * 135)
                    func extent(_ pos: Int, _ end: Int, _ origin: Int) -> Int {
                        if pos == 0 { return origin == 0 ? 16 - inset : inset }
                        if pos == end { return origin == 0 ? inset : 16 - inset }
                        return 16
                    }
                    for y in 0...45 {
                        for x in 0...72 {
                            let area = extent(x, 72, x0) * extent(y, 45, y0)
                            corner[(y + y0) * 240 + x + x0] = UInt8(29 + (226 * area + 128) / 256)
                        }
                    }
                    let field = sampled.segment(corner, width: 240, height: 135)
                    precondition(field.needsUniformShade(previous: false))
                }
            }
        }
        // The two exposed, opposite edges together cover the deficit.
        // Changing either edge must matter even when the sheet sizes stay fixed.
        for (rows, previous) in [(25, false), (20, true)] {
            var pair = [UInt8](repeating: 60, count: 10000)
            for (x0, y0) in [(3, 5), (77, 68)] {
                for y in y0..<(y0 + rows) {
                    for x in x0..<(x0 + 20) { pair[y * 100 + x] = 255 }
                }
                pair[y0 * 100 + x0 + 10] = 60
            }
            for mask in [0, 1, 2, 3, 0] {
                pair[5 * 100 + 2] = mask & 1 == 0 ? 60 : 145
                pair[(67 + rows) * 100 + 97] = mask & 2 == 0 ? 60 : 145
                let result = sampled.segment(pair, width: 100, height: 100)
                precondition(result.paperTiles == 40 * rows - 2)
                precondition(result.needsUniformShade(previous: previous) == (mask == 3))
            }
        }
        // The physical display edge cannot be treated as a black
        // reference for a gray strip beside a bright sheet.
        var grayBorder = [UInt8](repeating: 150, count: 240 * 135)
        for y in 0..<45 {
            for x in 1...71 { grayBorder[y * 240 + x] = 255 }
        }
        let inset = sampled.segment(grayBorder, width: 240, height: 135)
        precondition(inset.paperTiles == 3195 && !inset.needsUniformShade(previous: false))
        var below = (0..<10000).map { $0 < 950 ? UInt8(255) : 28 }
        for i in 950..<1050 { below[i] = 160 }
        precondition(!sampled.segment(below, width: 100, height: 100).needsUniformShade(previous: false))
        let frame: [UInt8] = (0..<10000).map { n in
            let x = n % 100, y = n / 100
            return min(x, y, 99 - x, 99 - y) < 2 ? 255 : 28
        }
        let ring = detector.segment(frame, width: 100, height: 100)
        precondition(!ring.needsUniformShade(previous: false))
        var halves = [UInt8](repeating: 0, count: 10000)
        for i in 0..<500 { halves[i] = 255; halves[9999 - i] = 255 }
        let pair = detector.segment(halves, width: 100, height: 100)
        precondition(pair.paperTiles == 1000 && pair.needsUniformShade(previous: false))
        for level in [177, 28, 172] {
            let dark = detector.segment(Array(repeating: UInt8(level), count: 10000), width: 100, height: 100)
            precondition(dark.paperTiles == 0)
        }
        // Disconnected 4x4 buttons cover 16% in total, but none is a page.
        let buttons: [UInt8] = (0..<10000).map { $0 % 10 < 4 && $0 / 100 % 10 < 4 ? 255 : 90 }
        precondition(detector.segment(buttons, width: 100, height: 100).paperTiles == 0)
        let pixels = [UInt8](repeating: 255, count: 104 * 100 * 4)
        let white = detector.analyze(bgra: pixels, stride: 104 * 4, width: 100, height: 100)
        precondition(white.paperTiles == 10000)
    }

    @MainActor
    static func checkBlankHold() async throws {
        let hold = BlankHold()
        var events = [Int]()
        hold.begin { events.append(1) }
        hold.cancel()
        hold.begin { events.append(2) }
        hold.begin { events.append(3) }
        precondition(events.isEmpty)
        try await Task.sleep(for: BlankHold.duration * 2)
        precondition(events == [2])
        hold.begin { events.append(4) }
        await Task.yield()
        hold.cancel()
        try await Task.sleep(for: BlankHold.duration * 2)
        precondition(events == [2])
    }

    @MainActor
    static func checkStartup() async throws {
        var late: (@Sendable (Error?) -> Void)?
        do {
            try await StreamStart.wait(timeout: .milliseconds(5)) { late = $0 }
            fatalError("missing startup timeout")
        } catch is StreamStart.TimedOut {}
        try await StreamStart.wait { finish in
            late?(CancellationError())
            finish(nil)
        }
        let canceled = Task {
            try await StreamStart.wait { _ in }
        }
        await Task.yield()
        canceled.cancel()
        do {
            try await canceled.value
            fatalError("cancelled startup resumed")
        } catch is CancellationError {}
    }

    static func main() async throws {
        checkBrightness()
        checkUniform()
        try await checkBlankHold()
        try await checkStartup()
        print("PASS coverage, brightness, blank hold and capture startup")
    }
}
