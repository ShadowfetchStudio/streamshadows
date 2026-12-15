import Foundation
import IOKit.pwr_mgt

/// Keep a scheduled session or file save running without lighting the display.
/// Active desktop capture also needs the display to remain awake.
public final class SleepPreventer: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var isActive = false
    private var displayAwake = false

    public init() {}

    public func beginPreventingSleep(reason: String = "StreamShadows is capturing, scheduling or saving media",
                                    keepDisplayAwake: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        guard !isActive || displayAwake != keepDisplayAwake else { return }

        var id: IOPMAssertionID = 0
        let assertion = keepDisplayAwake ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        let result = IOPMAssertionCreateWithName(
            assertion as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            if isActive { IOPMAssertionRelease(assertionID) }
            displayAwake = keepDisplayAwake
            assertionID = id
            isActive = true
        }
    }

    public func endPreventingSleep() {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }

    deinit {
        endPreventingSleep()
    }
}
