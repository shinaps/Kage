import AppKit

@MainActor
final class Session: NSObject, ObservableObject {
    @Published var strength = min(100 - BrightnessSlider.minimumBrightness,
                                  max(0, UserDefaults.standard.object(forKey: "strength") as? Int ?? 15)) {
        didSet {
            guard strength != oldValue else { return }
            UserDefaults.standard.set(strength, forKey: "strength")
            // At original brightness even a transparent shader still
            // invalidates the entire display on every moving frame.
            if strength == 0 || oldValue == 0 { sync() }
            else { for shade in shades.values { shade.setStrength(strength) } }
        }
    }
    @Published private(set) var running = false
    @Published private(set) var count = 0
    @Published private(set) var failures = 0
    private var shades = [CGDirectDisplayID: Shade]()
    private var sleeping = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(sync),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(sleep), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
    }

    func toggle() { running.toggle(); sync() }
    @objc private func sleep() { sleeping = true; sync() }
    @objc private func wake() { sleeping = false; sync() }

    @objc func sync() {
        let screens = running && strength > 0 && !sleeping ? NSScreen.screens : []
        var next = [CGDirectDisplayID: Shade]()
        for screen in screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  next[id] == nil else { continue }
            if let existing = shades.removeValue(forKey: id) {
                if existing.frame == screen.frame {
                    next[id] = existing
                    continue
                }
                existing.close()
            }
            next[id] = Shade(screen: screen, strength: strength)
        }
        for shade in shades.values { shade.close() }
        shades = next
        count = shades.count
        failures = screens.count - count
    }
}
