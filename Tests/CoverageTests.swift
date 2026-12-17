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

    @MainActor
    static func checkSettings() {
        let suite = "KageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // A brightness saved by an older installation must survive migration.
        defaults.set(50, forKey: "strength")
        let session = Session(defaults: defaults)
        precondition(session.threshold.percent == 10 && session.strength == 50)
        precondition(session.focusEnabled)
        session.focusEnabled = false
        session.threshold = AreaThreshold(25)
        let restored = Session(defaults: defaults)
        precondition(restored.threshold.percent == 25 && restored.strength == 50)
        precondition(!restored.focusEnabled)
        restored.focusEnabled = true
        restored.strength = 0
        restored.threshold = AreaThreshold(5)
        let original = Session(defaults: defaults)
        precondition(original.focusEnabled)
        precondition(original.threshold.percent == 5 && original.strength == 0)
    }

    static func checkArea() {
        precondition(AreaThreshold(Int.min).percent == 5 && AreaThreshold(Int.max).percent == 95)
        var previous: Float = 0
        for percent in AreaThreshold.range {
            let threshold = AreaThreshold(percent)
            let enter = threshold.cutoff(active: false) - threshold.offset
            let hold = threshold.cutoff(active: true) - threshold.offset
            precondition(enter > previous && enter < AreaThreshold.vote)
            precondition(abs((enter - hold) / AreaThreshold.vote - 0.02) < 0.001)
            previous = enter
            precondition(threshold.releasePercent == percent - 2)
            var active = false
            for (delta, expected) in [(-1, false), (0, true), (-1, true), (-2, true), (-3, false)] {
                let bin = (Double(percent + delta) / 2 + Double(threshold.offset) * 64).rounded()
                active = threshold.shouldHold(luma: bin / 64, active: active)
                precondition(active == expected)
            }
        }
    }

    @MainActor
    static func checkFocus(scale: CGFloat) {
        let bounds = CGRect(x: 0, y: 0, width: 3840 / scale, height: 2160 / scale)
        let root = CALayer()
        let tint = CALayer()
        root.addSublayer(tint)
        var sensors: [CALayer] { root.sublayers?.filter { $0 !== tint } ?? [] }
        let focus = RectFocus(bounds: bounds, scale: scale, makeSensors: { count, _ in
            (0..<count).map { _ in CALayer() }
        }, makeSafety: { _ in CALayer() })

        func respond(_ paper: [CGRect], reversed: Bool = false) {
            let batch = reversed ? Array(sensors.reversed()) : sensors
            for sensor in batch where sensor.superlayer != nil {
                let r = sensor.frame
                precondition(!r.isEmpty && !r.isInfinite)
                let area = paper.reduce(CGFloat.zero) { sum, page in
                    let part = r.intersection(page)
                    return part.isNull ? sum : sum + part.width * part.height
                }
                focus.backdropLayer(sensor, didChangeLuma: area / (r.width * r.height) * Double(AreaThreshold.vote))
            }
        }

        func scan(_ paper: [CGRect]) {
            focus.start(on: tint)
            let stale = sensors[0]
            focus.backdropLayer(stale, didChangeLuma: .nan)
            precondition(tint.mask == nil)
            for _ in 0..<48 {
                respond(paper)
                if tint.mask != nil {
                    // Inspect the first visible path before any later updates.
                    break
                }
            }
            precondition(tint.mask != nil)
            focus.backdropLayer(stale, didChangeLuma: 0)
            precondition(tint.mask != nil)
        }

        var shape: CAShapeLayer? {
            tint.mask?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
        }
        func contains(_ x: CGFloat, _ y: CGFloat) -> Bool {
            shape?.path?.contains(CGPoint(x: x, y: y)) == true
        }

        // A divider can jump in a single refresh. Only the vacated
        // strip should fade. Test repeated changes in both axes,
        // including an odd physical pixel at each backing scale.
        let pane = CGRect(x: 720 / scale, y: 180 / scale, width: 2520 / scale, height: 1800 / scale)
        for edge in [CGRectEdge.minXEdge, .maxXEdge, .minYEdge, .maxYEdge] {
            scan([pane])
            let mask = tint.mask
            let exterior = mask?.sublayers?.last
            exterior?.removeAnimation(forKey: "settle")
            var current = pane
            for amount: CGFloat in [205, 1, 100] {
                current = current.divided(atDistance: amount / scale, from: edge).remainder
                for step in 0..<12 {
                    respond([current], reversed: step.isMultiple(of: 2))
                    precondition(tint.mask === mask && exterior?.animationKeys() == nil)
                    precondition(shape?.path?.boundingBoxOfPath.contains(current) == true)
                }
                precondition(shape?.path?.boundingBoxOfPath == current)
            }
            for _ in 0..<4 where tint.mask != nil { respond([pane]) }
            precondition(tint.mask == nil)
            focus.stop()
        }

        // When both ends are missing, a single edge cannot locate
        // the whole page. Skip repeated full-size strip verification.
        scan([pane])
        let centered = pane.insetBy(dx: 48 / scale, dy: 0)
        for _ in 0..<16 {
            respond([centered])
            precondition(!sensors.contains { $0.frame.width == 48 / scale && $0.frame.height == pane.height })
            precondition(shape?.path?.boundingBoxOfPath == pane)
        }
        let oneSide = pane.divided(atDistance: 48 / scale, from: .minXEdge).remainder
        for _ in 0..<16 { respond([oneSide]) }
        precondition(shape?.path?.boundingBoxOfPath == oneSide)
        focus.stop()

        // Re-expanding in the middle of confirmation invalidates
        // the candidate. Never apply a late narrow mask to a wide page.
        scan([pane])
        let narrow = pane.divided(atDistance: 205 / scale, from: .minXEdge).remainder
        for _ in 0..<12 {
            if sensors.contains(where: { $0.frame.width == 205 / scale && $0.frame.height == pane.height }) {
                break
            }
            respond([narrow])
        }
        precondition(sensors.contains { $0.frame.width == 205 / scale && $0.frame.height == pane.height })
        for _ in 0..<8 {
            respond([pane])
            precondition(shape?.path?.boundingBoxOfPath == pane)
        }
        focus.stop()

        // A one-pixel offset on Retina puts both edges between points.
        // The exterior probes must not count a pixel inside the page.
        if scale == 2 {
            for x in [640.0, 640.5] {
                for y in [252.0, 252.5] {
                    let card = CGRect(x: x, y: y, width: 350, height: 330)
                    scan([card])
                    precondition(shape?.path?.boundingBoxOfPath == card)
                    focus.stop()
                }
            }
            return
        }

        // The last pixel belongs to the page. Leave the first pixel
        // outside untouched. Keep square paper corners protected.
        let isolated = CGRect(x: 1660, y: 600, width: 1160, height: 960)
        scan([isolated])
        for d: CGFloat in [-0.5, 0.5] {
            let expected = d < 0
            precondition(contains(isolated.minX - d, isolated.midY) == expected)
            precondition(contains(isolated.maxX + d, isolated.midY) == expected)
            precondition(contains(isolated.midX, isolated.minY - d) == expected)
            precondition(contains(isolated.midX, isolated.maxY + d) == expected)
        }
        precondition(contains(isolated.minX + 0.5, isolated.minY + 0.5))
        // A small diagonal translation can fall below all nine coarse
        // thresholds. Its four exposed corners still need protection.
        let guardBands = tint.mask?.sublayers?.first?.sublayers ?? []
        for x in [isolated.minX - 16, isolated.maxX + 16] {
            for y in [isolated.minY - 16, isolated.maxY + 16] {
                precondition(guardBands.contains { band in
                    band.frame.width <= 64 && band.frame.contains(CGPoint(x: x, y: y))
                })
            }
        }
        for _ in 0..<8 where tint.mask != nil {
            respond([isolated.offsetBy(dx: 1, dy: 0)])
        }
        precondition(tint.mask == nil)
        focus.stop()

        // Near the 5% trigger, neither dimension has to fill a scan
        // cell. Sliding the same sheet across cell seams must not
        // turn the dark surround into a border or expose white strips.
        for size in [CGSize(width: 700, height: 660), CGSize(width: 640, height: 720),
                     CGSize(width: 1250, height: 380), CGSize(width: 480, height: 960)] {
            for x in stride(from: 0, through: 640, by: 64) {
                for y in stride(from: 0, through: 720, by: 72) {
                    let page = CGRect(origin: CGPoint(x: x, y: y), size: size)
                    scan([page])
                    precondition(shape?.path?.boundingBoxOfPath == page)
                    focus.stop()
                }
            }
        }

        // A centered photograph can hide the entire horizontal
        // cross section, or most of both cross sections.
        for (page, image) in [
            (CGRect(x: 1280, y: 720, width: 700, height: 720),
             CGRect(x: 1280, y: 1020, width: 700, height: 120)),
            (CGRect(x: 1280, y: 720, width: 1280, height: 720),
             CGRect(x: 1380, y: 930, width: 1080, height: 300))
        ] {
            let (bottom, rest) = page.divided(atDistance: image.minY - page.minY, from: .minYEdge)
            let (top, band) = rest.divided(atDistance: page.maxY - image.maxY, from: .maxYEdge)
            let left = band.divided(atDistance: image.minX - page.minX, from: .minXEdge).slice
            let right = band.divided(atDistance: page.maxX - image.maxX, from: .maxXEdge).slice
            scan([bottom, top, left, right].filter { !$0.isEmpty })
            precondition(shape?.path?.boundingBoxOfPath == page)
            focus.stop()
        }

        // A photo can leave a strip too thin for a display-wide
        // measurement. Never reveal a rectangle that misses it.
        for y in [1430, 1590] {
            let caption = CGRect(x: 1280, y: y, width: 1280, height: 10)
            focus.start(on: tint)
            for _ in 0..<32 {
                respond([CGRect(x: 1280, y: 720, width: 1280, height: 500), caption])
                precondition(tint.mask == nil || contains(caption.midX, caption.midY))
            }
            focus.stop()
        }

        let card = CGRect(x: 1280, y: 504, width: 700, height: 660)
        for y in [550, 750, 1200] {
            scan([card, CGRect(x: 2160, y: y, width: 96, height: 64)])
            precondition(shape?.path?.boundingBoxOfPath == card)
            focus.stop()
        }

        // Sparse controls can overlap either the central projection
        // or both ends without forming a continuous white band.
        for (page, controls) in [
            (card, [CGRect(x: 2160, y: 550, width: 96, height: 64),
                    CGRect(x: 2450, y: 1080, width: 96, height: 64)]),
            (CGRect(x: 1280, y: 890, width: 1250, height: 380),
             [CGRect(x: 2660, y: 1048, width: 96, height: 64)]),
            (CGRect(x: 930, y: 420, width: 700, height: 600), []),
            (CGRect(x: 560, y: 560, width: 1440, height: 320), [])
        ] {
            scan([page] + controls)
            precondition(shape?.path?.boundingBoxOfPath == page)
            focus.stop()
        }

        // A second white strip can appear after the last edge sample
        // but before the surrounding darkness is restored.
        let wider = card.insetBy(dx: -12, dy: 0)
        focus.start(on: tint)
        var extended = false
        for _ in 0..<40 where tint.mask == nil {
            if sensors.contains(where: { $0.frame.width == 4 && $0.frame.height == card.height }) {
                extended = true
            }
            respond([extended ? wider : card])
        }
        precondition(extended && shape?.path?.boundingBoxOfPath == wider)
        focus.stop()

        let offsetPage = CGRect(x: 780, y: 530, width: 1250, height: 970)
        scan([offsetPage])
        precondition(shape?.path?.boundingBoxOfPath == offsetPage)
        focus.stop()

        let neighbor = CGRect(x: 2910, y: 600, width: 200, height: 960)
        scan([isolated])
        for _ in 0..<8 where tint.mask != nil { respond([isolated, neighbor]) }
        precondition(tint.mask == nil)
        focus.stop()

        // The new window can also arrive between the last edge
        // measurement and the first exterior baseline.
        focus.start(on: tint)
        for _ in 0..<16 {
            if sensors.first?.frame == CGRect(x: 0, y: 0, width: 3840, height: 600) { break }
            respond([isolated])
        }
        precondition(sensors.first?.frame.height == 600 && tint.mask == nil)
        let acrossCells = CGRect(x: 3060, y: 900, width: 360, height: 360)
        for _ in 0..<26 {
            respond([isolated, acrossCells])
            precondition(tint.mask == nil || contains(acrossCells.midX, acrossCells.midY))
        }
        focus.stop()

        let shallow = CGRect(x: 0, y: 0, width: 2560, height: 720)
        focus.start(on: tint)
        for _ in 0..<16 {
            if sensors.first?.frame == CGRect(x: 0, y: 720, width: 3840, height: 1440) { break }
            respond([shallow])
        }
        precondition(sensors.first?.frame.height == 1440 && tint.mask == nil)
        let above = CGRect(x: 1500, y: 1200, width: 360, height: 360)
        for _ in 0..<26 {
            respond([shallow, above])
            precondition(tint.mask == nil || contains(above.midX, above.midY))
        }
        focus.stop()

        // Changing page content during the fade must not restart
        // dimming. A new area outside the frame must restore protection.
        let sheet = CGRect(x: 96, y: 302, width: 2880, height: 1620)
        let photo = [CGRect(x: 96, y: 302, width: 2880, height: 376),
                     CGRect(x: 96, y: 1394, width: 2880, height: 528)]
        scan(photo)
        precondition(contains(sheet.midX, sheet.midY))
        let originalPath = shape?.path
        precondition(originalPath?.boundingBoxOfPath == sheet)
        let bandAcrossProbe = [CGRect(x: 96, y: 302, width: 2880, height: 1100),
                               CGRect(x: 96, y: 1830, width: 2880, height: 92)]
        let fade = tint.mask?.sublayers?.last
        precondition(fade?.animation(forKey: "settle") != nil)
        // Remove the first animation to catch re-registration. The
        // on-display test checks the fade while it is still running.
        fade?.removeAnimation(forKey: "settle")
        let flushPhoto = [CGRect(x: 96, y: 302, width: 2880, height: 1100)]
        let middle = [CGRect(x: 96, y: 600, width: 2880, height: 900)]
        let inset = [sheet.insetBy(dx: 400, dy: 210)]
        let corner = [CGRect(x: 96, y: 302, width: 2000, height: 1100)]
        let threeMargins = [CGRect(x: 496, y: 302, width: 2080, height: 1200)]
        for page in [[sheet], photo, bandAcrossProbe, flushPhoto, middle, inset, corner, threeMargins, [sheet]] {
            for _ in 0..<12 {
                respond(page)
                precondition(shape?.path != nil && shape?.path == originalPath)
                precondition(shape?.animationKeys() == nil)
                precondition(fade === tint.mask?.sublayers?.last && fade?.animationKeys() == nil)
            }
        }
        for _ in 0..<6 where tint.mask != nil {
            respond([sheet.offsetBy(dx: 450, dy: 0)])
        }
        precondition(tint.mask == nil)
        focus.stop()

        // Starting with white paper must not train the model to trim
        // a later slide's full-width dark photo or thin white caption.
        scan([sheet])
        let caption = CGRect(x: 96, y: 1790, width: 2880, height: 8)
        let thinCaption = [CGRect(x: 96, y: 302, width: 2880, height: 1220),
                           CGRect(x: 96, y: 1790, width: 1080, height: 8)]
        let nearCaption = [thinCaption[0], CGRect(x: 96, y: 1640, width: 2880, height: 8)]
        let shallowCaption = [CGRect(x: 96, y: 302, width: 2880, height: 1440),
                              CGRect(x: 96, y: 1842, width: 2592, height: 3)]
        for page in [flushPhoto, flushPhoto + [caption], thinCaption, nearCaption, shallowCaption, [sheet]] {
            for _ in 0..<16 {
                respond(page)
                precondition(shape?.path?.boundingBoxOfPath == sheet)
            }
        }
        focus.stop()

        scan([sheet])
        for _ in 0..<15 { respond(inset) }
        let secondWindow = CGRect(x: 3150, y: 540, width: 560, height: 1080)
        for _ in 0..<12 where tint.mask != nil { respond(inset + [secondWindow]) }
        precondition(tint.mask == nil)
        focus.stop()

        let avatar = CGRect(x: 3140, y: 920, width: 300, height: 300)
        scan(photo + [avatar])
        for _ in 0..<12 {
            respond([sheet, avatar])
            precondition(shape?.path?.boundingBoxOfPath == sheet)
        }
        focus.stop()

        let tall = CGRect(x: 1345, y: 55, width: 1150, height: 1330)
        scan([tall])
        precondition(shape?.path?.boundingBoxOfPath == tall)
        focus.stop()

        // Staggered slides and a bright camera occupy different rows.
        // The center participant and the gaps must stay clear.
        let upper = CGRect(x: 80, y: 1132, width: 1200, height: 676)
        let camera = CGRect(x: 1320, y: 416, width: 1200, height: 676)
        let right = upper.offsetBy(dx: 2480, dy: 0)
        scan([upper, camera, right])
        for tile in [upper, camera, right] {
            for x in [tile.minX + 0.5, tile.maxX - 0.5] {
                precondition(contains(x, tile.midY))
            }
            precondition(!contains(tile.midX, tile.minY - 0.5))
            precondition(!contains(tile.midX, tile.maxY + 0.5))
        }
        precondition(!contains(camera.midX, upper.midY))
        focus.stop()

        // Losing a white edge at the display boundary must also
        // invalidate a full-screen mask when the window shrinks.
        scan([bounds])
        for _ in 0..<10 where tint.mask != nil { respond([isolated]) }
        precondition(tint.mask == nil)
        focus.stop()

        // If a fine measurement cannot locate an edge, a padded
        // approximation must never become visible in its place.
        focus.start(on: tint)
        for _ in 0..<24 {
            if sensors.first.map({ min($0.frame.width, $0.frame.height) <= 20 }) == true {
                respond([])
            } else {
                respond([isolated])
            }
            precondition(tint.mask == nil)
        }
        focus.stop()

        // A temporarily hidden edge must recover even if none of
        // the coarse cell totals change after the failed fit.
        focus.start(on: tint)
        var interrupted = false
        for _ in 0..<40 where tint.mask == nil {
            if !interrupted && sensors.first?.frame.width == 20 {
                respond([])
                interrupted = true
            } else {
                respond([isolated])
            }
        }
        precondition(interrupted && shape?.path?.boundingBoxOfPath == isolated)
        focus.stop()

        // A tall page may straddle two columns without filling either.
        for page in [CGRect(x: 1520, y: 0, width: 800, height: 1200),
                     CGRect(x: 1600, y: 0, width: 640, height: 1440),
                     CGRect(x: 1620, y: 0, width: 600, height: 1440),
                     CGRect(x: 1620, y: 216, width: 600, height: 1728),
                     CGRect(x: 1470, y: 0, width: 420, height: 2160)] {
            scan([page])
            for y in [page.minY + 8, page.midY, page.maxY - 8] {
                precondition(contains(page.midX, y))
            }
            focus.stop()
        }

        // A full-width photo inside a continuous sheet must not turn
        // into a cutout. The gutters cross the paper above and below it.
        for height: CGFloat in [590, 720, 740] {
            scan([CGRect(x: 640, y: 130, width: 2560, height: height),
                  CGRect(x: 640, y: 2030 - height, width: 2560, height: height)])
            for x: CGFloat in [680, 1920, 3160] {
                for y: CGFloat in [360, 1080, 1800] { precondition(contains(x, y)) }
            }
            precondition(!contains(200, 1080))
            focus.stop()
        }

        scan([CGRect(x: 640, y: 0, width: 2560, height: 560),
              CGRect(x: 640, y: 880, width: 2560, height: 560)])
        for x: CGFloat in [680, 1920, 3160] {
            for y: CGFloat in [360, 720, 1080] { precondition(contains(x, y)) }
        }
        focus.stop()

        // A two-row gallery need not align with the three scan rows.
        let slides = [CGRect(x: 275, y: 1109, width: 1073, height: 705),
                      CGRect(x: 2492, y: 1109, width: 1073, height: 705)]
        let avatars = [CGRect(x: 660, y: 585, width: 300, height: 300),
                       CGRect(x: 2878, y: 585, width: 300, height: 300)]
        for gallery in [slides, slides + avatars] {
            scan(gallery)
            for (slide, avatar) in zip(slides, avatars) {
                for x in [slide.minX + 45, slide.maxX - 45] {
                    precondition(contains(x, 1120) && contains(x, 1800))
                    if gallery == slides { precondition(!contains(x, 960)) }
                }
                precondition(!contains(avatar.midX, avatar.maxY))
                precondition(!contains(avatar.midX, avatar.midY))
            }
            focus.stop()
        }

        for height: CGFloat in [300, 400] {
            scan([CGRect(x: 640, y: 0, width: 2560, height: height),
                  CGRect(x: 640, y: 1440 - height, width: 2560, height: height)])
            precondition(contains(1920, 8) && contains(1920, 1432))
            focus.stop()
        }

        // The page ends partway through a column. Isolated avatars
        // across the gap cannot extend that edge to the next column.
        let speakers = [420, 920, 1420].map { CGRect(x: 3140, y: $0, width: 200, height: 200) }
        scan([CGRect(x: 275, y: 360, width: 2630, height: 1440)] + speakers)
        for speaker in speakers {
            precondition(contains(2890, speaker.midY))
            precondition(!contains(speaker.minX, speaker.midY))
        }
        focus.stop()

        // Slide a sheet across a column. The corners may contribute
        // only a small fraction of a cell on either side.
        for offset in stride(from: CGFloat.zero, through: 640, by: 16) {
            scan([CGRect(x: offset, y: 0, width: 2560, height: 300),
                  CGRect(x: offset, y: 1140, width: 2560, height: 300)])
            for x in [offset + 8, offset + 2552] {
                for y: CGFloat in [160, 720, 1280] { precondition(contains(x, y)) }
            }
            focus.stop()
        }

        scan([bounds])
        precondition(contains(1, 1) && contains(3839, 2159))
        focus.stop()

        scan([CGRect(x: 65, y: 55, width: 1150, height: 610),
              CGRect(x: 3250, y: 1495, width: 520, height: 610)])
        precondition(contains(640, 360) && contains(3510, 1800) && !contains(1920, 1080))
        focus.stop()

        // A sheet across the right gutter must not join the two
        // independent left panels across their dark participant.
        scan([CGRect(x: 65, y: 55, width: 1150, height: 610),
              CGRect(x: 65, y: 1495, width: 1150, height: 610),
              CGRect(x: 1900, y: 55, width: 1800, height: 2050)])
        precondition(!contains(640, 1080) && contains(2560, 1080))
        focus.stop()

        // A participant separating bright panels must stay outside all
        // solid rectangles, including on diagonals and inside an L.
        for layout in [[0, 2], [0, 8], [0, 1, 4], [0, 1, 6, 7], [0, 2, 4, 6, 8]] {
            let grid = (0..<9).map {
                CGRect(x: 65 + 1280 * ($0 % 3), y: 55 + 720 * ($0 / 3), width: 1150, height: 610)
            }
            scan(layout.map { grid[$0] })
            for (i, tile) in grid.enumerated() {
                precondition(contains(tile.midX, tile.midY) == layout.contains(i))
            }
            if layout.count == 5 {
                let remaining = layout.filter { $0 != 4 }.map { grid[$0] }
                for _ in 0..<32 where tint.mask != nil { respond(remaining) }
                precondition(tint.mask == nil)
            }
            focus.stop()
            precondition(tint.mask == nil && sensors.allSatisfy { $0.superlayer == nil })
        }
    }

    @MainActor
    static func main() {
        checkBrightness()
        checkSettings()
        checkArea()
        checkFocus(scale: 1)
        checkFocus(scale: 2)
        // The same in-between signal must retain either state. A bad
        // sample cannot change the threshold used on the next frame.
        var active = false
        for (bin, expected): (Double, Bool) in [(5, false), (6, true), (.nan, true),
                                               (5, true), (4, false), (.infinity, false)] {
            active = AreaThreshold.standard.shouldHold(luma: bin / 64, active: active)
            precondition(active == expected)
        }
        print("PASS brightness, saved settings, area thresholds, focus and display hysteresis")
    }
}
