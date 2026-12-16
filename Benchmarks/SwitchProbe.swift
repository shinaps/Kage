import AppKit
import ScreenCaptureKit

// Only retain measurements from a marked test panel. Exclude neither Kage
// nor the fixture: the subject here is the final composite, not its input.
private final class Reader: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "jp.shinaps.Kage.probe")
    var rows = [[Int]]()
    let appearance: Bool
    // The smallest white ring is only 13 pt thick. At 4:1 downsampling
    // the sample can blend in the dark edge even when Kage is off.
    var scale: Int { appearance ? 1 : 4 }

    init(appearance: Bool) { self.appearance = appearance }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              info.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              let image = sample.imageBuffer, CVPixelBufferGetWidth(image) == 1920 / scale,
              CVPixelBufferGetHeight(image) == 800 / scale,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return }
        let pitch = CVPixelBufferGetBytesPerRow(image)
        func green(_ x: Int, _ y: Int) -> Int { Int(bytes[(y / scale) * pitch + (x / scale) * 4 + 1]) }
        // A flash can obliterate the marks themselves. Once the first
        // marked frame arrives, retain even frames missing both marks.
        let active = green(20, 20) <= 4 && green(1900, 780) <= 4
        guard active || !rows.isEmpty else { return }
        let stamp = Int(sample.presentationTimeStamp.seconds * 1000)
        if appearance {
            // The black notch identifies an open sheet independently of
            // the paper color. Keep a failed exposure in its actual phase.
            // Sample both sides: the edge facing the sheet can darken
            // while the far half of a button looks unchanged.
            var button = 255
            for index in 0..<5 {
                let y = 80 + 64 * index
                button = min(button, green(820, y), green(844, y),
                             green(832, y - 12), green(832, y + 12))
            }
            rows.append([stamp, green(20, 20), green(1900, 780), green(400, 100),
                         green(600, 400), green(336, 300), green(800, 400),
                         button, green(1650, 400)])
            return
        }
        rows.append([stamp, green(20, 20), green(1900, 780), green(600, 360),
                     green(900, 360), green(1650, 400), green(1780, 400)])
    }
}

@main @MainActor enum SwitchProbe {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let argument = CommandLine.arguments.dropFirst().first
        let appearance = argument == "appearance" || argument == "opening"
        let condition = argument == "appearance" ? nil : argument
        let top = 1160
        let reader = Reader(appearance: appearance)
        var stream: SCStream?
        // Even enumerating shareable content can trigger a recording
        // permission request. A presentation clock only needs geometry.
        if condition == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
                  display.width == 3840, display.height == 2160 else { throw ProbeError.requires4K }
            let config = SCStreamConfiguration()
            // Keep the entire changing sheet clear of macOS alerts. Even a
            // partial occlusion can change whether it crosses the 10% threshold.
            config.sourceRect = CGRect(x: 960, y: top, width: 1920, height: 800)
            config.width = 1920 / reader.scale
            config.height = 800 / reader.scale
            // Keep every update. A 60 Hz limiter can drop a frame just short of 16.67 ms.
            config.minimumFrameInterval = .zero
            config.queueDepth = 6
            config.showsCursor = false
            config.capturesAudio = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let capture = SCStream(filter: filter, configuration: config, delegate: nil)
            try capture.addStreamOutput(reader, type: .screen, sampleHandlerQueue: reader.queue)
            try await capture.startCapture()
            stream = capture
        } else {
            guard NSScreen.screens.first?.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160)
            else { throw ProbeError.requires4K }
        }
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 3840, height: 2160), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.setFrame(CGRect(x: 0, y: 0, width: 3840, height: 2160), display: false)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.backgroundColor = NSColor(srgbRed: 0.36, green: 0.36, blue: 0.36, alpha: 1)
        let board = panel.contentView!
        func box(_ parent: NSView, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: NSColor) -> NSView {
            let view = NSView(frame: CGRect(x: x, y: Int(parent.bounds.height) - y - h, width: w, height: h))
            view.wantsLayer = true
            view.layer?.backgroundColor = color.cgColor
            parent.addSubview(view)
            return view
        }
        let canvas = box(board, 960, top, 1920, 800, NSColor(srgbRed: 0.36, green: 0.36, blue: 0.36, alpha: 1))
        let sheet = box(canvas, 300, 20, 1200, 760, .white)
        _ = box(canvas, 10, 10, 20, 20, .black)
        _ = box(canvas, 1890, 770, 20, 20, .black)
        _ = box(canvas, 1772, 390, 16, 20, .white)
        if appearance {
            sheet.isHidden = true
            sheet.setFrameSize(CGSize(width: 480, height: 760))
            _ = box(sheet, 90, 70, 20, 20, .black)
            _ = box(sheet, 20, 220, 440, 122, .black)
            _ = box(sheet, 28, 270, 16, 20, .white)
            // Small marks on a dark toolbar must stay readable even on
            // the very first frame after a nearby sheet becomes visible.
            _ = box(canvas, 792, 390, 16, 20, .white)
            for index in 0..<5 {
                let size = 36 + 4 * index
                let button = box(canvas, 832 - size / 2, 80 + 64 * index - size / 2, size, size, .white)
                button.layer?.cornerRadius = CGFloat(size) / 2
                _ = box(button, size / 2 - 5, size / 2 - 5, 10, 10, .black)
            }
        }
        let tick = box(canvas, 110, 390, 8, 20, .black)
        // The same resize can stay below the threshold (short sheet)
        // or above it (second fixed sheet), or cross it in both directions.
        if condition == "large" { _ = box(board, 970, 120, 1250, 540, .white) }
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        var clock: PresentationClock?
        if condition != nil {
            guard let layer = canvas.layer, let meter = PresentationClock(parent: layer) else {
                throw ProbeError.noClock
            }
            clock = meter
        }
        var times = [Int]()
        // Cross the 10% threshold without ever uncovering the center
        // probe on the page. A double tint is as invalid as a white gap.
        let burst = condition == "burst"
        for phase in 0..<(burst ? 25 : 13) {
            times.append(Int(CACurrentMediaTime() * 1000))
            if appearance {
                sheet.isHidden = phase.isMultiple(of: 2)
            } else {
                sheet.setFrameSize(CGSize(width: phase.isMultiple(of: 2) ? 480 : 1200,
                                          height: condition == "small" ? 480 : 760))
            }
            // In each group, reverse the first shrink before the usual
            // 400 ms observation ends. Keep the second as a control.
            let reverse = burst && phase % 4 == 2
            // Exercise both sustained darkness and quick reversals.
            // Short closes alone hid a stale glyph in the two-pass prototype.
            let cold = appearance && phase < 12 && phase.isMultiple(of: 4)
            let steps = reverse ? 8 + (phase / 4) * 2 : (cold ? 100 : 45)
            for step in 0..<steps {
                tick.setFrameOrigin(CGPoint(x: 110 + 2 * step, y: 390))
                try await Task.sleep(for: .milliseconds(9))
            }
        }
        if let clock {
            times.append(Int(CACurrentMediaTime() * 1000))
            let frames = try await clock.finish()
            let data = try JSONEncoder().encode(["phases": times, "presented": frames])
            print(String(decoding: data, as: UTF8.self))
            return
        }
        guard let stream else { throw ProbeError.noClock }
        try await stream.stopCapture()
        let rows = reader.queue.sync { reader.rows }
        print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
    }

    enum ProbeError: Error { case requires4K, noClock }
}
