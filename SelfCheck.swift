import AppKit
import IOKit.pwr_mgt

@MainActor
func runSelfChecks() {
    NSApplication.shared.setActivationPolicy(.prohibited)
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
    let schedule = SleepSchedule(deadline: deadline + .seconds(60), date: beforeMidnight, now: deadline)
    precondition(schedule.minutes == 1 && schedule.localTime == clockTime(beforeMidnight))
    precondition(SleepSchedule(deadline: deadline + .milliseconds(250), date: beforeMidnight, now: deadline).minutes == 1)
    precondition(SleepSchedule(deadline: deadline, date: beforeMidnight, now: deadline).minutes == 0)
    print("PASS: remaining minutes round up and reach zero at expiry")

    for (identifier, twelveHour) in [
        ("en_US", true), ("en_US@hours=h23", false), ("de_DE", false), ("de_DE@hours=h12", true),
        ("ar_EG", true), ("ja_JP", false), ("zh-Hant_TW", true)
    ] {
        let base = Locale(identifier: identifier)
        let locale = englishLocale(base)
        let time = clockTime(.now, locale: locale)
        precondition(locale.region == base.region, "Lost the region of \(identifier)")
        precondition(time.hasPrefix("Today at ") && time.utf8.contains { (48...57).contains($0) }, time)
        precondition((time.hasSuffix("AM") || time.hasSuffix("PM")) == twelveHour, "\(identifier): \(time)")
        precondition(shortDuration(90, locale: locale) == "1 hr, 30 min")
    }
    print("PASS: dates and durations stay English and keep the region and 12/24-hour setting")

    // A path keeps the test preferences out of ~/Library/Preferences.
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent("bedtime.self-check.\(getpid())").path
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    var sleepRequests = 0
    let session = Session(requestSleep: {
        precondition(assertionTypes().isEmpty, "Sleep requested before the assertion was released")
        sleepRequests += 1
        return "Simulated sleep request failure"
    }, defaults: defaults)
    defer { session.cancel() }

    session.start(for: .milliseconds(40))
    precondition(assertionTypes() == ["PreventUserIdleSystemSleep"], "Expected exactly one idle system sleep assertion")
    session.start(for: .milliseconds(160))
    precondition(assertionTypes() == ["PreventUserIdleSystemSleep"], "Restart duplicated the assertion")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    precondition(sleepRequests == 0, "Replaced timer fired")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.20))
    precondition(sleepRequests == 1 && session.deadline == nil && session.error == "Simulated sleep request failure")
    postWillSleep()
    precondition(session.lastSleep == nil, "Failed request left a receipt")
    precondition(session.error != nil, "Sleep hid an undismissed error")
    session.dismissError()
    precondition(session.error == nil)
    print("PASS: real idle-only assertion, deadline replacement, release before one-shot request, and error reporting")

    session.start(for: .milliseconds(40))
    session.cancel()
    precondition(session.deadline == nil && assertionTypes().isEmpty)
    session.start(for: .milliseconds(40))
    precondition(session.deadline != nil && assertionTypes() == ["PreventUserIdleSystemSleep"])
    postWillSleep()
    precondition(session.deadline == nil && assertionTypes().isEmpty)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    precondition(sleepRequests == 1)
    print("PASS: cancel and simulated NSWorkspace system sleep both release the assertion and suppress sleep requests")

    checkArmingFailures(defaults)
    checkExtend(defaults)
    checkReceipt(defaults, suite: suite)
    checkDockMenu(defaults)
    checkUpdates(defaults)

    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    precondition(connection != mach_port_t(MACH_PORT_NULL), "Could not open IOKit power-management connection")
    precondition(IOServiceClose(connection) == kIOReturnSuccess)
    print("PASS: opened and closed the IOKit power-management connection without requesting sleep")
}

@MainActor
private func checkArmingFailures(_ defaults: UserDefaults) {
    var held = true
    var connectionFailure: String?
    let session = Session(
        requestSleep: { preconditionFailure("Failed arming requested sleep") },
        checkConnection: { connectionFailure }, assertionIsHeld: { _ in held }, defaults: defaults
    )
    func expectNothingArmed() {
        precondition(session.deadline == nil && session.schedule == nil && assertionTypes().isEmpty)
        precondition(session.error?.hasPrefix("No timer is set.") == true)
    }
    held = false
    session.start(for: .milliseconds(20))
    expectNothingArmed()
    held = true
    connectionFailure = "Simulated connection failure"
    session.start(for: .milliseconds(20))
    expectNothingArmed()
    connectionFailure = nil
    session.start(for: .seconds(60))
    precondition(session.error == nil && session.deadline != nil)
    connectionFailure = "Simulated connection failure"
    session.start(for: .milliseconds(20))
    expectNothingArmed()
    spin(0.06)

    let dropped = Session(requestSleep: { preconditionFailure("Failed arming requested sleep") }, defaults: defaults)
    dropped.start(for: .seconds(60))
    precondition(IOPMAssertionRelease(IOPMAssertionID(assertions()[0]["AssertionId"] as! Int)) == kIOReturnSuccess)
    dropped.extend()
    precondition(dropped.deadline == nil && dropped.error?.hasPrefix("No timer is set.") == true)
    precondition(assertionTypes().isEmpty)
    dropped.start(for: .seconds(60))
    precondition(dropped.error == nil && dropped.deadline != nil && assertionTypes().count == 1)
    dropped.cancel()
    precondition(dropped.error == nil && assertionTypes().isEmpty)
    print("PASS: a failed arming check reports its reason and leaves no timer or assertion")
}

@MainActor
private func checkExtend(_ defaults: UserDefaults) {
    var sleepRequests = 0
    let session = Session(requestSleep: { sleepRequests += 1; return nil }, defaults: defaults)
    session.extend()
    precondition(session.deadline == nil, "Extend started a timer")

    session.start(for: .milliseconds(40))
    let first = session.deadline!
    let ids = assertionIDs()
    session.extend()
    session.extend()
    precondition(session.deadline == first + .seconds(30 * 60), "Extend didn’t add to the existing deadline")
    precondition(ids.count == 1 && assertionIDs() == ids, "Extend replaced the assertion")
    spin(0.08)
    precondition(sleepRequests == 0, "Extended timer fired at its old deadline")

    // The deadline passes and its handler is queued while the main thread is busy; extend still wins.
    session.start(for: .milliseconds(20))
    Thread.sleep(forTimeInterval: 0.06)
    session.extend()
    spin(0.06)
    precondition(sleepRequests == 0 && session.deadline != nil, "Expiry beat an extend that ran first")

    session.start(for: .milliseconds(20))
    spin(0.06)
    session.extend()
    precondition(sleepRequests == 1 && session.deadline == nil, "Extend revived a finished timer")

    session.start(for: .seconds(1425 * 60 + 30))
    let nearCap = session.deadline
    session.extend()
    precondition(session.schedule?.canExtend == false && session.deadline == nearCap, "Extend passed 24 hours")
    session.start(for: .seconds(1425 * 60))
    session.extend()
    precondition(session.schedule?.minutes == 1440 && session.schedule?.canExtend == false)
    session.cancel()
    print("PASS: extend moves one deadline, keeps its assertion, handles expiry, and stops at 24 hours")
}

@MainActor
private func checkReceipt(_ defaults: UserDefaults, suite: String) {
    let session = Session(requestSleep: { nil }, confirmationWindow: .milliseconds(150), defaults: defaults)
    func expire() {
        session.start(for: .milliseconds(10))
        spin(0.05)
        precondition(session.deadline == nil)
    }
    postWillSleep()
    session.start(for: .seconds(60))
    postWillSleep()
    session.start(for: .seconds(60))
    session.cancel()
    postWillSleep()
    precondition(session.lastSleep == nil, "Manual sleep or cancel left a receipt")

    expire()
    precondition(session.lastSleep == nil, "Receipt recorded before macOS confirmed sleep")
    spin(0.2)
    precondition(session.error != nil, "Unconfirmed request wasn’t reported")
    postWillSleep()
    precondition(session.lastSleep == nil, "Stale request matched a later sleep")
    precondition(session.error == nil, "Late sleep left the didn’t-start-sleeping error")

    expire()
    session.start(for: .seconds(60))
    postWillSleep()
    precondition(session.lastSleep == nil, "Request survived a new timer")

    expire()
    Thread.sleep(forTimeInterval: 0.2)
    postWillSleep()
    precondition(session.lastSleep == nil, "Late notification matched before cleanup ran")

    expire()
    postWillSleep()
    let receipt = session.lastSleep
    precondition(receipt.map { abs($0.timeIntervalSinceNow) < 1 } == true, "Confirmed sleep left no receipt")
    spin(0.2)
    precondition(session.error == nil, "Confirmed sleep was reported as a failure")
    postWillSleep()
    precondition(session.lastSleep == receipt, "Second sleep reused the request")
    precondition(Session(defaults: UserDefaults(suiteName: suite)!).lastSleep == receipt, "Receipt didn’t persist")
    print("PASS: only a promptly confirmed Bedtime request leaves a receipt, and it persists")
}

@MainActor
private func checkDockMenu(_ defaults: UserDefaults) {
    let session = Session(requestSleep: { preconditionFailure("Dock check requested sleep") }, defaults: defaults)
    let controller = BedtimeController(session: session)
    func menu() -> NSMenu { controller.applicationDockMenu(NSApplication.shared)! }
    func choose(_ title: String) {
        let menu = menu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
    }
    precondition(menu().items.map(\.title) == ["Sleep in"] + presetMinutes.map { shortDuration($0) })
    choose(shortDuration(60))
    precondition(session.schedule?.minutes == 60)
    precondition(menu().items.map(\.title) == [
        "Sleep scheduled: \(session.schedule!.localTime)", "Extend 15 Minutes", "Cancel Timer"
    ])
    choose("Extend 15 Minutes")
    precondition(session.schedule?.minutes == 75)
    choose("Cancel Timer")
    precondition(session.deadline == nil && assertionTypes().isEmpty)
    print("PASS: Dock menu starts, extends, and cancels the same timer")
}

/// Posted only inside this process; the Mac does not sleep.
@MainActor
private func postWillSleep() {
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
}

@MainActor
func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

private func assertionTypes() -> [String] {
    assertions().map { $0[kIOPMAssertionTypeKey] as? String ?? "(unknown)" }
}

private func assertionIDs() -> [Int] {
    assertions().compactMap { $0["GlobalUniqueID"] as? Int }
}

private func assertions() -> [[String: Any]] {
    var byProcess: Unmanaged<CFDictionary>?
    let result = IOPMCopyAssertionsByProcess(&byProcess)
    precondition(result == kIOReturnSuccess, "Could not inspect active IOKit assertions")
    return (byProcess?.takeRetainedValue() as NSDictionary?)?[NSNumber(value: getpid())] as? [[String: Any]] ?? []
}
