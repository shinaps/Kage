import AppKit
import SwiftUI
import Combine

// A popover pinned above the shading space may be absent from AppKit's
// window list. Expose it only while it is open.
@MainActor
private final class KageApplication: NSApplication {
    weak var settings: NSWindow?

    override func accessibilityWindows() -> [Any]? {
        if let settings { return [settings] }
        return super.accessibilityWindows()
    }

    override func accessibilityFocusedWindow() -> Any? {
        settings ?? super.accessibilityFocusedWindow()
    }
}

@main
@MainActor
final class Kage: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let session = Session()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private var observation: AnyCancellable?

    static func main() {
        // LaunchServices normally reuses the app, but a second executable
        // started directly must never put a second mask over the first.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("jp.shinaps.Kage.lock").path
        let lock = open(path, O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        let app = KageApplication.shared
        let delegate = Kage()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.toolTip = "Kage"
        popover.delegate = self
        popover.behavior = .transient
        observation = session.$count.sink { [weak self] count in
            let symbol = count > 0 ? "circle.lefthalf.filled" : "circle.dashed"
            self?.item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Kage")
        }
        session.toggle()
        if session.failures > 0 { toggle() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return true
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            if popover.contentViewController == nil {
                popover.contentViewController = NSHostingController(rootView: MenuView(session: session))
            }
            // AppKit otherwise positions a 320 pt placeholder before
            // SwiftUI lays out the taller settings view over the menu bar.
            if let controller = popover.contentViewController {
                popover.contentSize = controller.view.fittingSize
            }
            // Keep the arrow clear of the bottom of the clickable status item.
            let anchor = button.bounds.divided(atDistance: button.bounds.height / 2,
                                               from: button.isFlipped ? .maxYEdge : .minYEdge).slice
            popover.show(relativeTo: anchor, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidShow(_ notification: Notification) {
        guard let window = popover.contentViewController?.view.window else { return }
        window.title = "Kage 設定"
        window.setAccessibilityElement(true)
        window.setAccessibilityRole(.window)
        window.setAccessibilitySubrole(.floatingWindow)
        // AppKit resets the level even when reusing the same popover window.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        DisplaySpace.controls?.pin(window)
        (NSApp as? KageApplication)?.settings = window
    }

    func popoverDidClose(_ notification: Notification) {
        (NSApp as? KageApplication)?.settings = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        if session.running { session.toggle() }
        DisplaySpace.closeAll()
    }
}

private struct MenuView: View {
    @ObservedObject var session: Session

    private var title: String {
        guard Bundle.main.object(forInfoDictionaryKey: "KagePreview") as? Bool == true,
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return "Kage" }
        return "Kage 試作 \(build)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(title, systemImage: "circle.lefthalf.filled").font(.title2.bold())
                Spacer()
                Button(session.running ? "一時停止" : "再開") { session.toggle() }
            }
            Text("画面収録なし").font(.headline)
            if session.running && session.strength == 0 {
                Text("明るさ100％のため補正を停止中")
            } else if session.running {
                Text(session.count == 0 ? "この環境では補正を開始できませんでした。" :
                    "\(session.count)台のディスプレイで自動調光中")
            } else {
                Text("一時停止中")
            }
            if session.failures > 0 {
                Text("補正できない画面があるため、再試行してください。")
                Button("再試行") { session.sync() }
            }
            Divider()
            Text("明るい面を検出すると、画面全体をいったん暗くし、範囲が分かると周囲の明るさを戻します。")
                .font(.caption).foregroundStyle(.secondary)
            AreaSlider(threshold: $session.threshold)
            BrightnessSlider(title: "補正中の明るさ", strength: $session.strength)
            Text("100％で元の明るさに戻ります。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button("終了") { NSApp.terminate(nil) }
        }
        .padding(18).frame(width: 320).fixedSize(horizontal: false, vertical: true)
    }
}
