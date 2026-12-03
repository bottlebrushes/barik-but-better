import Foundation

/// Tracks whether the auto-hidden system menu bar is currently revealed.
///
/// macOS 27 moved the menu bar into MenuBarAgent. While the menu bar is
/// auto-hidden, MenuBarAgent keeps a transparent window at
/// `kCGStatusWindowLevel` across the menu bar strip, so a click meant for a bar
/// below that level reveals the system menu bar instead of reaching the bar.
/// The reveal itself is driven by an event tap, not by that window, so the bar
/// can sit above it while the menu bar is hidden and drop back below the menu
/// bar while it is revealed.
///
/// Uses private SkyLight calls (resolved at runtime, same approach as
/// SketchyBar): window server notifications 1301 (hidden) and 1302 (revealed),
/// and `SLSIsMenuBarVisibleOnSpace` for the current state.
final class MenuBarRevealMonitor {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias MenuBarVisibleFn = @convention(c) (Int32, UInt64) -> Bool
    private typealias NotifyHandler = @convention(c) (
        UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?
    ) -> Void
    private typealias RegisterNotifyFn = @convention(c) (
        NotifyHandler, UInt32, UnsafeMutableRawPointer?
    ) -> Int32

    private static let menuBarHiddenEvent: UInt32 = 1301
    private static let menuBarRevealedEvent: UInt32 = 1302

    private let connection: Int32
    private let activeSpace: ActiveSpaceFn
    private let menuBarVisible: MenuBarVisibleFn
    private let onChange: () -> Void

    /// Returns nil when the SkyLight symbols are unavailable.
    /// `onChange` runs on the main queue after every reveal or hide.
    init?(onChange: @escaping () -> Void) {
        guard
            let skyLight = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
            let connectionSym = dlsym(skyLight, "SLSMainConnectionID"),
            let activeSpaceSym = dlsym(skyLight, "SLSGetActiveSpace"),
            let visibleSym = dlsym(skyLight, "SLSIsMenuBarVisibleOnSpace"),
            let registerSym = dlsym(skyLight, "SLSRegisterNotifyProc")
        else {
            return nil
        }

        connection = unsafeBitCast(connectionSym, to: ConnectionFn.self)()
        activeSpace = unsafeBitCast(activeSpaceSym, to: ActiveSpaceFn.self)
        menuBarVisible = unsafeBitCast(visibleSym, to: MenuBarVisibleFn.self)
        self.onChange = onChange

        let register = unsafeBitCast(registerSym, to: RegisterNotifyFn.self)
        let handler: NotifyHandler = { _, _, _, context in
            guard let context else { return }
            let monitor = Unmanaged<MenuBarRevealMonitor>.fromOpaque(context)
                .takeUnretainedValue()
            DispatchQueue.main.async { monitor.onChange() }
        }
        // The window server keeps calling the handler for the life of the
        // process and there is no unregister call, so keep the monitor alive
        // for the same span.
        let context = Unmanaged.passRetained(self).toOpaque()
        _ = register(handler, Self.menuBarHiddenEvent, context)
        _ = register(handler, Self.menuBarRevealedEvent, context)
    }

    /// Whether the system menu bar is shown on the active space, either
    /// because auto-hide is off or because it is currently revealed.
    var isMenuBarVisible: Bool {
        menuBarVisible(connection, activeSpace(connection))
    }
}
