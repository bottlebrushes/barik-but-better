import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac awake with an IOKit power assertion, optionally for a set time.
///
/// By default the assertion prevents idle system sleep while still letting
/// the display sleep; `keepDisplayAwake` keeps the display on as well. The
/// assertion only blocks *idle* sleep: choosing Sleep or closing the lid still
/// sleeps the Mac. macOS drops the assertion if Barik quits.
final class CaffeinateManager: ObservableObject {
    static let shared = CaffeinateManager()

    @Published private(set) var isActive = false
    /// Length of the current timed session; nil while off or running indefinitely.
    @Published private(set) var duration: TimeInterval?
    /// When the current timed session ends; nil while off or running indefinitely.
    @Published private(set) var endDate: Date?
    @Published private(set) var keepsDisplayAwake = false

    private var assertionID = IOPMAssertionID(kIOPMNullAssertionID)
    private var expiryTimer: Timer?

    private init() {
        // Timers do not advance while the Mac sleeps; catch sessions that
        // ended during sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil)
    }

    func toggle(keepDisplayAwake: Bool) {
        if isActive {
            deactivate()
        } else {
            activate(duration: nil, keepDisplayAwake: keepDisplayAwake)
        }
    }

    /// Starts (or restarts) a session; `duration` nil runs until turned off.
    func activate(duration: TimeInterval?, keepDisplayAwake: Bool) {
        releaseAssertion()

        let type =
            keepDisplayAwake
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep
        var id = IOPMAssertionID(kIOPMNullAssertionID)
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Barik Caffeinate" as CFString,
            &id)
        guard result == kIOReturnSuccess else {
            print("CaffeinateManager: failed to create power assertion: \(result)")
            resetState()
            return
        }

        assertionID = id
        isActive = true
        keepsDisplayAwake = keepDisplayAwake
        self.duration = duration
        endDate = duration.map { Date().addingTimeInterval($0) }
        scheduleExpiry()
    }

    func deactivate() {
        releaseAssertion()
        resetState()
    }

    private func resetState() {
        isActive = false
        duration = nil
        endDate = nil
        keepsDisplayAwake = false
    }

    private func releaseAssertion() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard assertionID != IOPMAssertionID(kIOPMNullAssertionID) else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = IOPMAssertionID(kIOPMNullAssertionID)
    }

    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let endDate else { return }
        let timer = Timer(fire: endDate, interval: 0, repeats: false) { [weak self] _ in
            self?.expireIfDue()
        }
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    private func expireIfDue() {
        guard let endDate else { return }
        if endDate <= Date() {
            deactivate()
        } else {
            scheduleExpiry()
        }
    }

    @objc private func systemDidWake() {
        expireIfDue()
    }
}
