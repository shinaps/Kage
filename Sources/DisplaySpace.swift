import AppKit

/// During native full screen transitions even stationary, all-Spaces panels
/// slide behind the application. Keep only Kage's floating windows in
/// process-owned overlay spaces, independent of both moving desktops.
@MainActor
final class DisplaySpace {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias Show = @convention(c) (Int32, CFArray) -> Void
    private typealias Attach = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Void

    private static var active: [DisplaySpace] = []

    // Termination must not initialize a space that was never needed.
    static func closeAll() {
        for space in active.reversed() { space.close() }
        active.removeAll()
    }

    static let shade = DisplaySpace(level: .statusBar)
    // Window levels alone did not keep the settings popover above the pinned shade.
    static let controls = DisplaySpace(level: .popUpMenu)
    private let connection: Int32
    private var space: UInt64
    private let attach: Attach
    private let destroy: Destroy

    private init?(level windowLevel: NSWindow.Level) {
        // SkyLight has no public ABI. Keep AppKit behavior on untested macOS
        // majors and resolve the complete lifecycle before creating anything.
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            // AppKit already loads SkyLight for this process.
            guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        guard let main = symbol("SLSMainConnectionID", Connection.self),
              let create = symbol("SLSSpaceCreate", Create.self),
              let level = symbol("SLSSpaceSetAbsoluteLevel", SetLevel.self),
              let show = symbol("SLSShowSpaces", Show.self),
              let attach = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", Attach.self),
              let destroy = symbol("SLSSpaceDestroy", Destroy.self) else { return nil }
        let connection = main()
        guard connection > 0 else { return nil }
        let space = create(connection, 1, 0)
        guard space != 0 else { return nil }
        self.connection = connection
        self.space = space
        self.attach = attach
        self.destroy = destroy
        level(connection, space, Int32(windowLevel.rawValue))
        show(connection, [NSNumber(value: space)] as CFArray)
        Self.active.append(self)
    }

    func pin(_ panel: NSWindow) {
        guard space != 0, panel.windowNumber > 0 else { return }
        // Move our own panel out of its prior memberships in the same call.
        attach(connection, space, [NSNumber(value: panel.windowNumber)] as CFArray, 7)
    }

    private func close() {
        guard space != 0 else { return }
        destroy(connection, space)
        space = 0
    }
}
