import AppKit
import SwiftUI

/// Horizontal extent of the camera notch on the screen the bar is drawn on,
/// in that screen's local coordinates (0 = the screen's left edge).
struct BarNotch: Equatable {
    let minX: CGFloat
    let maxX: CGFloat

    var width: CGFloat { maxX - minX }

    /// `nil` for screens without a notch. Only the widths of the auxiliary
    /// areas are used, so the result does not depend on where the screen sits
    /// in the global display arrangement.
    init?(screen: NSScreen?) {
        guard let screen,
            let left = screen.auxiliaryTopLeftArea,
            let right = screen.auxiliaryTopRightArea
        else { return nil }
        let minX = left.width
        let maxX = screen.frame.width - right.width
        guard maxX > minX else { return nil }
        self.minX = minX
        self.maxX = maxX
    }
}

extension EnvironmentValues {
    /// The notch of the screen the bar is on; `nil` on screens without one.
    @Entry var barNotch: BarNotch? = nil
}

/// `notch`: empty space covering the camera notch. `MenuBarLayout` sizes and
/// positions it over the notch; on screens without a notch it takes no space.
struct NotchWidget: View {
    var body: some View {
        Color.clear
    }
}

/// Reports the screen of the window hosting it, initially and whenever the
/// window moves to another screen or the display configuration changes.
struct BarScreenReader: NSViewRepresentable {
    let onChange: (NSScreen?) -> Void

    func makeNSView(context: Context) -> ScreenTrackingView {
        let view = ScreenTrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ScreenTrackingView, context: Context) {
        nsView.onChange = onChange
    }
}

final class ScreenTrackingView: NSView {
    var onChange: ((NSScreen?) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(
                self, selector: #selector(screenMayHaveChanged),
                name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(
                self, selector: #selector(screenMayHaveChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        screenMayHaveChanged()
    }

    /// Deferred so the report never lands inside a SwiftUI update, and so the
    /// app delegate has moved the panel before the screen is read.
    @objc private func screenMayHaveChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onChange?(self.window?.screen)
        }
    }
}
