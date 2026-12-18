import AppKit

// Keep the two displays in phase. Measure separately from the screen probe
// so neither a recording encoder nor an additional stream affects GPU load.
@main @MainActor enum Load {
    // From build 25 a panel can be visible before its stream is ready.
    // Older versions show it only after capture starts and have no title.
    static let earlyPanels: Bool = {
        guard let pid = Int32(CommandLine.arguments.last ?? ""),
              let url = NSRunningApplication(processIdentifier: pid)?.bundleURL,
              let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(version) else { return true }
        return build >= 25
    }()

    // Pausing removes both panels while leaving the process, signature
    // and saved brightness unchanged. A missing panel invalidates the run.
    static func verifyPanels() throws {
        if CommandLine.arguments.last == "--without-kage" {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: "jp.shinaps.Kage").isEmpty
            else { throw LoadError.unexpectedKage }
            return
        }
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]] ?? []
        let panels = windows.compactMap { window -> (CGRect, Bool)? in
            guard let pid = window["kCGWindowOwnerPID"] as? Int32,
                  String(pid) == CommandLine.arguments.last,
                  let frame = window["kCGWindowBounds"] as? [String: CGFloat],
                  let x = frame["X"], let y = frame["Y"],
                  let w = frame["Width"], let h = frame["Height"] else { return nil }
            return (CGRect(x: x, y: y, width: w, height: h), window["kCGWindowName"] as? String == "Kage")
        }
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                  case let matches = panels.filter({ $0.0 == CGDisplayBounds(id) }),
                  matches.count == 1, !earlyPanels || matches[0].1
            else { throw LoadError.inactive }
        }
    }

    static func main() async {
        do { try await measure() }
        catch {
            FileHandle.standardError.write(Data("Load unavailable (\(error))\n".utf8))
            exit(2)
        }
    }

    static func measure() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let screens = NSScreen.screens
        guard screens.count == 2, screens.allSatisfy({ $0.frame.size == CGSize(width: 3840, height: 2160) })
        else { throw LoadError.requiresTwo4KDisplays }
        // The signed app creates its two streams sequentially. After a
        // restart the PID exists before the second shade appears. Wait only
        // during startup, never excuse lost panels during measurement.
        if CommandLine.arguments.contains("--wait-ready") {
            // With both streams delayed twice, their 1 s and 2 s
            // deadlines take 6 s before the third round can start.
            let end = ProcessInfo.processInfo.systemUptime + 9
            while true {
                do { try verifyPanels(); return }
                catch LoadError.inactive where ProcessInfo.processInfo.systemUptime < end {
                    try await Task.sleep(for: .milliseconds(80))
                }
            }
        }
        try verifyPanels()
        if CommandLine.arguments.contains("--check-only") { return }
        #if FOCUS_PACE
        let mixed = false
        #else
        let mixed = CommandLine.arguments.contains("--mixed")
        #endif
        let sheets = screens.map { screen -> (NSPanel, NSView, NSView, NSView) in
            let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.setFrame(screen.frame, display: false)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.level = .floating
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
            window.backgroundColor = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.14, alpha: 1)
            let page = NSView(frame: CGRect(x: 140, y: 160, width: 1450, height: 1700))
            page.wantsLayer = true
            page.isHidden = mixed
            page.layer?.backgroundColor = NSColor(srgbRed: 0.76, green: 0.76, blue: 0.76, alpha: 1).cgColor
            window.contentView!.addSubview(page)
            let ink = NSView(frame: CGRect(x: 72, y: 40, width: 1260, height: 1500))
            for i in 0..<28 {
                let label = NSTextField(labelWithString: "Kage    文字と余白のテスト    01    02    03    04    05    06    07")
                label.font = .systemFont(ofSize: 26)
                label.textColor = .black
                label.frame = CGRect(x: 0, y: i * 51, width: 1240, height: 44)
                ink.addSubview(label)
            }
            page.addSubview(ink)
            // A small animation can invalidate far more of the display than
            // its bounds. Keep the same scene in every phase for comparison.
            let indicator = NSView(frame: CGRect(x: 520, y: 63, width: 160, height: 62))
            indicator.wantsLayer = true
            indicator.layer?.backgroundColor = NSColor(srgbRed: 0.62, green: 0.66, blue: 0.69, alpha: 1).cgColor
            window.contentView!.addSubview(indicator)
            window.orderFrontRegardless()
            return (window, page, ink, indicator)
        }
        // Keep the presentation probe out of power measurements. The
        // continuously animated Metal patch itself changes idle behaviour.
        #if FOCUS_PACE
        let board = sheets[0].0.contentView!
        board.wantsLayer = true
        guard let layer = board.layer, let meter = PresentationClock(parent: layer) else { throw LoadError.inactive }
        // A focused run starts directly in the requested phase. Its cold
        // start cannot replace the continuous three-phase acceptance run.
        struct Diagnostic: Encodable {
            let times: [Int]
            let stoppedEarly: Bool
        }
        let phase = CommandLine.arguments.dropFirst().dropLast().first
        var stoppedEarly = false
        let offset: Double
        switch phase {
        case nil, "single": offset = 0
        case "dual": offset = 4
        case "move": offset = 8
        default: throw LoadError.inactive
        }
        sheets[1].1.isHidden = offset == 0
        let start = CACurrentMediaTime()
        var checked = -1
        while true {
            let elapsed = CACurrentMediaTime() - start
            if elapsed >= (phase == nil ? 12 : 1.7) { break }
            if phase != nil && elapsed > 0.6 && meter.hasGap(since: start) {
                stoppedEarly = true
                break
            }
            let t = elapsed + offset
            if Int(t) > checked {
                try verifyPanels()
                checked = Int(t)
            }
            if t >= 4 && sheets[1].1.isHidden { sheets[1].1.isHidden = false }
            for (_, page, ink, _) in sheets where !page.isHidden {
                if t < 8 {
                    ink.setFrameOrigin(CGPoint(x: 72, y: 40 + 35 * sin(t * 8)))
                } else {
                    page.setFrameOrigin(CGPoint(x: 140 + 720 * (1 - cos((t - 8) * 3)), y: 160))
                }
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        let times = try await meter.finish().map { $0 - Int(start * 1000) }
        try verifyPanels()
        let encoder = JSONEncoder()
        let result = try phase == nil ? encoder.encode(times) :
            encoder.encode(Diagnostic(times: times, stoppedEarly: stoppedEarly))
        print(String(decoding: result, as: UTF8.self))
        #else
        // Keep the first page still for another five seconds so the
        // cost of locating it can be separated from ongoing compositing.
        let hold: Double = CommandLine.arguments.contains("--settled") ? 5 : 0
        let start = ProcessInfo.processInfo.systemUptime
        print("ready")
        fflush(nil)
        var checked = -1
        while true {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let t = elapsed - hold
            if Int(elapsed) > checked {
                try verifyPanels()
                checked = Int(elapsed)
            }
            if t >= 20 { break }
            for (index, sheet) in sheets.enumerated() {
                let (_, page, ink, indicator) = sheet
                if mixed {
                    if t >= 15 {
                        // 5.8% of each display remains below the exit threshold.
                        if page.frame.width != 800 {
                            page.setFrameSize(CGSize(width: 800, height: 600))
                            page.layer?.masksToBounds = true
                            ink.isHidden = true
                            page.isHidden = false
                        }
                        page.setFrameOrigin(CGPoint(x: 140 + 720 * (1 - cos((t - 15) * 3)), y: 160))
                    } else if t >= 5 {
                        if t >= 10 && index == 0 && page.isHidden { page.isHidden = false }
                        indicator.setFrameOrigin(CGPoint(x: 520 + 64 * sin(t * 8), y: 63))
                    }
                } else if t >= 15 {
                    indicator.setFrameOrigin(CGPoint(x: 520 + 64 * sin(t * 8), y: 63))
                } else if t >= 10 {
                    page.setFrameOrigin(CGPoint(x: 140 + 720 * (1 - cos((t - 10) * 3)), y: 160))
                } else if t >= 5 {
                    ink.setFrameOrigin(CGPoint(x: 72, y: 40 + 35 * sin(t * 8)))
                }
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        #endif
        for (window, _, _, _) in sheets { window.orderOut(nil) }
    }
    enum LoadError: Error { case requiresTwo4KDisplays, inactive, unexpectedKage }
}
