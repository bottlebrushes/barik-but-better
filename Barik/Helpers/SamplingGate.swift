import AppKit
import SwiftUI

/// Decides whether periodic samplers should run right now.
///
/// The gate closes while the bar window is not visible (a fullscreen app's
/// space, a locked screen, the bar ordered out), while the displays or the
/// whole system sleep, and while the login session is switched out. Samplers
/// stop their timers while it is closed and re-prime their counters when it
/// opens again, so the first sample after a pause never spans the gap.
final class SamplingGate: ObservableObject {
    static let shared = SamplingGate()

    @Published private(set) var isOpen = true

    private weak var barWindow: NSWindow?
    private var systemAsleep = false
    private var screensAsleep = false
    private var sessionInactive = false

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(occlusionStateDidChange(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil)

        let workspace = NSWorkspace.shared.notificationCenter
        let observers: [(NSNotification.Name, Selector)] = [
            (NSWorkspace.willSleepNotification, #selector(systemWillSleep)),
            (NSWorkspace.didWakeNotification, #selector(systemDidWake)),
            (NSWorkspace.screensDidSleepNotification, #selector(screensDidSleep)),
            (NSWorkspace.screensDidWakeNotification, #selector(screensDidWake)),
            (NSWorkspace.sessionDidResignActiveNotification, #selector(sessionDidResignActive)),
            (NSWorkspace.sessionDidBecomeActiveNotification, #selector(sessionDidBecomeActive)),
        ]
        for (name, selector) in observers {
            workspace.addObserver(self, selector: selector, name: name, object: nil)
        }
    }

    /// Registers the window hosting the bar; its occlusion state drives the gate.
    func track(_ window: NSWindow) {
        guard barWindow !== window else { return }
        barWindow = window
        recompute()
    }

    @objc private func occlusionStateDidChange(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === barWindow else { return }
        recompute()
    }

    @objc private func systemWillSleep() {
        systemAsleep = true
        recompute()
    }

    @objc private func systemDidWake() {
        systemAsleep = false
        recompute()
    }

    @objc private func screensDidSleep() {
        screensAsleep = true
        recompute()
    }

    @objc private func screensDidWake() {
        screensAsleep = false
        recompute()
    }

    @objc private func sessionDidResignActive() {
        sessionInactive = true
        recompute()
    }

    @objc private func sessionDidBecomeActive() {
        sessionInactive = false
        recompute()
    }

    private func recompute() {
        let barVisible = barWindow.map { $0.occlusionState.contains(.visible) } ?? true
        let open = barVisible && !systemAsleep && !screensAsleep && !sessionInactive
        if open != isOpen {
            isOpen = open
        }
    }
}

/// Zero-size background view that reports the bar window to `SamplingGate`.
struct SamplingGateWindowReader: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowReportingView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReportingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                SamplingGate.shared.track(window)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
