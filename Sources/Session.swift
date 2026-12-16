import AppKit
import ScreenCaptureKit

@MainActor
final class Session: NSObject, ObservableObject {
    enum State: Equatable {
        case ready, starting, running, denied, failed, paused
    }

    @Published private(set) var state: State = .ready
    // A pending capture is retained for cancellation but cannot yet
    // provide a brightness reading.
    @Published private var tracking = Set<CGDirectDisplayID>()
    var screens: Int { tracking.count }
    @Published private(set) var failures = 0
    @Published var common = min(100 - BrightnessSlider.minimumBrightness,
                                max(0, UserDefaults.standard.object(forKey: "strength") as? Int ?? 15)) {
        didSet {
            UserDefaults.standard.set(common, forKey: "strength")
            redraw()
        }
    }
    private func redraw() {
        for overlay in overlays.values { overlay.draw(common: common) }
    }
    private var captures: [CGDirectDisplayID: Capture] = [:]
    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    private var startup: Task<Void, Never>?
    private var enabled = false
    private var sleeping = false
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(sleep), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
    }

    var active: Bool { state == .starting || state == .running }

    func start() {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            state = .denied
            return
        }
        enabled = true
        reconfigure()
    }

    func pause() {
        enabled = false
        stopAll()
        state = .paused
    }

    private func stopAll() {
        startup?.cancel()
        startup = nil
        for overlay in overlays.values { overlay.clearImage() }
        for capture in captures.values { capture.stop() }
        captures.removeAll()
        overlays.removeAll()
        tracking.removeAll()
        failures = 0
    }

    @objc private func sleep() {
        sleeping = true
        stopAll()
        if enabled { state = .starting }
    }

    @objc private func wake() {
        sleeping = false
        reconfigure()
    }

    @objc private func screenChange() {
        // Space changes may send screen notifications without changing geometry.
        let screens = NSScreen.screens
        if active, !overlays.isEmpty, screens.count == overlays.count, screens.allSatisfy({ screen in
            guard let id = screen.displayID else { return false }
            return overlays[id]?.frame == screen.frame
        }) { return }
        reconfigure()
    }

    private func reconfigure() {
        guard enabled, !sleeping else { return }
        stopAll()
        state = .starting
        startup = Task {
            do {
                try Task.checkCancellation()
                for screen in NSScreen.screens {
                    guard let id = screen.displayID, overlays[id] == nil else { continue }
                    overlays[id] = Overlay(screen: screen)
                }
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                guard !Task.isCancelled else { return }
                guard let app = content.applications.first(where: {
                    $0.processID == ProcessInfo.processInfo.processIdentifier
                }) else { throw KageError.missingDisplay }
                // A screen may have gone away while the list was loading.
                for id in overlays.keys where !content.displays.contains(where: { $0.displayID == id }) {
                    fail(id)
                }
                try await connect(content.displays, excluding: app)
                try Task.checkCancellation()
                if captures.isEmpty { throw KageError.missingDisplay }
                state = .running
            } catch {
                if !Task.isCancelled { failed() }
            }
        }
    }

    private func connect(_ displays: [SCDisplay], excluding app: SCRunningApplication) async throws {
        // The capture service can be busy for several seconds. Give every
        // screen a chance before retrying a stalled one.
        var pending = displays
        var seconds = 1
        while !pending.isEmpty {
            var retry = [SCDisplay]()
            for display in pending {
                try Task.checkCancellation()
                let id = display.displayID
                do {
                    try await startStream(display, excluding: app, timeout: .seconds(seconds))
                } catch is StreamStart.TimedOut {
                    try Task.checkCancellation()
                    captures.removeValue(forKey: id)?.stop()
                    if seconds < 8 && CGPreflightScreenCaptureAccess() {
                        retry.append(display)
                    } else { fail(id) }
                } catch {
                    try Task.checkCancellation()
                    fail(id)
                }
            }
            pending = retry
            seconds *= 2
        }
    }

    private func startStream(_ display: SCDisplay, excluding app: SCRunningApplication,
                             timeout: Duration) async throws {
        let id = display.displayID
        guard captures[id] == nil else { return }
        guard let overlay = overlays[id] else { throw KageError.missingDisplay }
        let width = max(1, display.width / 16)
        let height = max(1, display.height / 16)
        let capture = Capture()
        captures[id] = capture
        try await capture.start(display: display, excluding: app, width: width, height: height, timeout: timeout)
        guard captures[id] === capture else { return }
        overlay.captureReady()
        tracking.insert(id)
        Task {
            for await signal in capture.events {
                guard captures[id] === capture else { return }
                switch signal {
                case .frame(let coverage):
                    overlay.update(coverage, common: common)
                case .blank:
                    overlay.blank()
                }
            }
            // Finishing cannot be displaced by a late frame in the one-slot buffer.
            if captures[id] === capture { fail(id) }
        }
    }

    private func fail(_ id: CGDirectDisplayID) {
        if let overlay = overlays.removeValue(forKey: id) {
            overlay.clearImage()
        }
        captures.removeValue(forKey: id)?.stop()
        failures += 1
        tracking.remove(id)
        if captures.isEmpty && state == .running { failed() }
    }

    private func failed() {
        enabled = false
        stopAll()
        state = CGPreflightScreenCaptureAccess() ? .failed : .denied
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
