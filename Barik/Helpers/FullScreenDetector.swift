import AppKit

/// Whether a full-screen app is in front on a screen: the screen shows a
/// native full-screen space, or the frontmost app has a window covering the
/// whole screen (players and games that go full screen without a space of
/// their own).
enum FullScreenDetector {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias SpaceTypeFn = @convention(c) (Int32, UInt64) -> Int32

    /// SkyLight's type for a full-screen app's own space.
    private static let fullScreenSpaceType: Int32 = 4

    private static let skyLight: (Int32, ActiveSpaceFn, SpaceTypeFn)? = {
        guard
            let handle = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
            let connection = dlsym(handle, "SLSMainConnectionID"),
            let activeSpace = dlsym(handle, "SLSGetActiveSpace"),
            let spaceType = dlsym(handle, "SLSSpaceGetType")
        else { return nil }
        return (
            unsafeBitCast(connection, to: ConnectionFn.self)(),
            unsafeBitCast(activeSpace, to: ActiveSpaceFn.self),
            unsafeBitCast(spaceType, to: SpaceTypeFn.self)
        )
    }()

    static func isFullScreenInFront(on screen: NSScreen) -> Bool {
        isFullScreenSpaceActive() || frontmostAppCovers(screen)
    }

    private static func isFullScreenSpaceActive() -> Bool {
        guard let (connection, activeSpace, spaceType) = skyLight else { return false }
        return spaceType(connection, activeSpace(connection)) == fullScreenSpaceType
    }

    private static func frontmostAppCovers(_ screen: NSScreen) -> Bool {
        guard
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            let primary = NSScreen.screens.first,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        // Window bounds are in screen coordinates from the primary screen's
        // top left.
        let screenBounds = CGRect(
            x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
            width: screen.frame.width, height: screen.frame.height)
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                window[kCGWindowLayer as String] as? Int == 0,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return frame.contains(screenBounds)
        }
    }
}
