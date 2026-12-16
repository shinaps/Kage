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
        popover.contentViewController = NSHostingController(rootView: MenuView(session: session))
        observation = session.$state.sink { [weak self] state in
            let symbol = state == .running ? "circle.lefthalf.filled" : "circle.dashed"
            self?.item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Kage")
        }
        if CGPreflightScreenCaptureAccess() { session.start() }
        else { toggle() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return true
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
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
        session.pause()
        DisplaySpace.closeAll()
    }
}

private struct MenuView: View {
    @ObservedObject var session: Session
    private var label: String {
        switch session.state {
        case .ready: "白い紙面などのまぶしさを抑えます。"
        case .starting: session.screens == 0 ? "画面の取得を準備中…" : "\(session.screens)台で動作中。残りを準備中…"
        case .running: "\(session.screens)台の画面を個別に自動判定中"
        case .paused: "一時停止中 · 画面の取得も停止"
        case .denied: "画面収録の許可が必要です"
        case .failed: "補正を開始できませんでした"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Kage", systemImage: "circle.lefthalf.filled").font(.title2.bold())
                Spacer()
                if session.active {
                    Button("一時停止") { session.pause() }
                }
            }
            Text(label).font(.headline)
            if session.state == .denied || session.state == .ready {
                Text("明るい場所を探すため、画面収録の許可を使います。映像はこのMac内で処理し、保存・送信しません。音声は取得しません。")
                if session.state == .denied {
                    Button("システム設定を開く") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Text("Kage を許可し、必要に応じて開き直してください。").foregroundStyle(.secondary)
                }
            }
            if session.failures > 0 {
                Text("補正できない画面があります。一時停止してから再開してください。")
            }
            if !session.active {
                Button {
                    session.start()
                } label: {
                    Text(session.state == .ready ? "許可して始める" : session.state == .paused ? "再開" : "再試行")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
            }
            Divider()
            BrightnessSlider(title: "共通の明るさ", strength: $session.common)
            Text("明るい面が画面の10％以上になると、その画面全体を補正します。8％未満で補正を解除します。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("100%で元の明るさ。動作中は画面を取得します。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("終了") { NSApp.terminate(nil) }.buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 322)
    }
}
