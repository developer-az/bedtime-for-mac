import AppKit
import IOKit.pwr_mgt

@MainActor
func runSelfChecks() {
    precondition(customMinutes(" \t30\n") == 30)
    precondition(customMinutes("1") == 1 && customMinutes("1440") == 1440)
    for input in ["", "0", "1441", "-1", "+1", "1.5", "1 2", "９", "99999999999999999999"] {
        precondition(customMinutes(input) == nil, "Accepted invalid duration: \(input)")
    }
    let deadline = DispatchTime(uptimeNanoseconds: 2_500_000_000)
    precondition(remainingSeconds(until: deadline, now: DispatchTime(uptimeNanoseconds: 1_000_000_000)) == 2)
    precondition(remainingSeconds(until: deadline, now: deadline) == 0)
    precondition(remainingSeconds(until: deadline, now: deadline + .seconds(1)) == 0)
    print("PASS: custom duration and monotonic remaining time")

    let form = DurationForm()
    precondition(!form.isExpanded)
    form.isExpanded = true
    form.text = "0"
    form.invalid = true
    form.reset()
    precondition(!form.isExpanded && form.text.isEmpty && !form.invalid)
    print("PASS: custom form defaults to collapsed and reset clears the draft and validation")

    let beforeMidnight = ISO8601DateFormatter().date(from: "2026-12-28T23:59:30Z")!
    let schedule = SleepSchedule(deadline: deadline + .seconds(60), now: deadline, date: beforeMidnight)
    precondition(schedule.minutes == 1 && schedule.date == beforeMidnight.addingTimeInterval(60))
    let subsecond = SleepSchedule(deadline: deadline + .milliseconds(250), now: deadline, date: beforeMidnight)
    precondition(subsecond.minutes == 1 && subsecond.date == beforeMidnight.addingTimeInterval(0.25))
    precondition(SleepSchedule(deadline: deadline, now: deadline, date: beforeMidnight).minutes == 0)
    print("PASS: display snapshot across midnight and at expiry")

    var sleepRequests = 0
    let session = Session {
        precondition(assertionTypes().isEmpty, "Sleep requested before the assertion was released")
        sleepRequests += 1
        return "Simulated sleep request failure"
    }
    defer { session.cancel() }

    session.start(for: .milliseconds(40))
    precondition(assertionTypes() == ["PreventUserIdleSystemSleep"], "Expected exactly one idle system sleep assertion")
    session.start(for: .milliseconds(160))
    precondition(assertionTypes() == ["PreventUserIdleSystemSleep"], "Restart duplicated the assertion")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    precondition(sleepRequests == 0, "Replaced timer fired")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.20))
    precondition(sleepRequests == 1 && session.deadline == nil && session.error == "Simulated sleep request failure")
    print("PASS: real idle-only assertion, deadline replacement, release before one-shot request, and error reporting")

    session.start(for: .milliseconds(40))
    session.cancel()
    precondition(session.deadline == nil && assertionTypes().isEmpty)
    session.start(for: .milliseconds(40))
    precondition(session.deadline != nil && assertionTypes() == ["PreventUserIdleSystemSleep"])
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    precondition(session.deadline == nil && assertionTypes().isEmpty)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    precondition(sleepRequests == 1)
    print("PASS: cancel and simulated NSWorkspace system sleep both release the assertion and suppress sleep requests")

    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    precondition(connection != mach_port_t(MACH_PORT_NULL), "Could not open IOKit power-management connection")
    precondition(IOServiceClose(connection) == kIOReturnSuccess)
    print("PASS: opened and closed the IOKit power-management connection without requesting sleep")
}

private func assertionTypes() -> [String] {
    var byProcess: Unmanaged<CFDictionary>?
    let result = IOPMCopyAssertionsByProcess(&byProcess)
    precondition(result == kIOReturnSuccess, "Could not inspect active IOKit assertions")
    let assertions = (byProcess?.takeRetainedValue() as NSDictionary?)?[NSNumber(value: getpid())]
        as? [[String: Any]] ?? []
    return assertions.map { $0[kIOPMAssertionTypeKey] as? String ?? "(unknown)" }
}
