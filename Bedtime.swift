import AppKit
import IOKit.pwr_mgt
import OSLog
import SwiftUI

private let assertionType = "PreventUserIdleSystemSleep"
let presetMinutes = [30, 60, 120, 240]
let maximumMinutes = 1440
let extensionMinutes = 15

func customMinutes(_ input: String) -> Int? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.utf8.allSatisfy({ (48...57).contains($0) }),
          let minutes = Int(text), (1...maximumMinutes).contains(minutes) else { return nil }
    return minutes
}

func remainingSeconds(until deadline: DispatchTime, now: DispatchTime = .now()) -> Int {
    let end = deadline.uptimeNanoseconds
    let current = now.uptimeNanoseconds
    guard current < end else { return 0 }
    return Int((end - current - 1) / 1_000_000_000 + 1)
}

private func isHeld(_ assertion: IOPMAssertionID) -> Bool {
    let properties = IOPMAssertionCopyProperties(assertion)?.takeRetainedValue() as NSDictionary?
    return properties?[kIOPMAssertionLevelKey] as? Int == kIOPMAssertionLevelOn
}

private func checkPowerConnection() -> String? {
    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    guard connection != mach_port_t(MACH_PORT_NULL) else {
        return "Couldn’t connect to macOS power management."
    }
    IOServiceClose(connection)
    return nil
}

private func sleepNow() -> String? {
    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    guard connection != mach_port_t(MACH_PORT_NULL) else {
        return "Couldn’t connect to macOS power management to request sleep."
    }
    defer { IOServiceClose(connection) }
    let result = IOPMSleepSystem(connection)
    switch result {
    case kIOReturnSuccess:
        return nil
    case kIOReturnNotPrivileged, kIOReturnNotPermitted:
        return "macOS denied the sleep request (\(hex(result))). Bedtime needs to run as the console user."
    default:
        return "macOS rejected the sleep request (\(hex(result)))."
    }
}

private func hex(_ result: IOReturn) -> String {
    String(format: "0x%08x", UInt32(bitPattern: result))
}

func onMainRunLoop(_ work: @escaping @MainActor @Sendable () -> Void) {
    let runLoop = CFRunLoopGetMain()
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated { work() }
    }
    CFRunLoopWakeUp(runLoop)
}

@MainActor
final class Session: NSObject {
    private static let receiptKey = "lastSleep"
    private static let unconfirmedError =
        "macOS accepted the sleep request but didn’t start sleeping. Your Mac may still be awake."
    private let requestSleep: () -> String?
    private let checkConnection: () -> String?
    private let assertionIsHeld: (IOPMAssertionID) -> Bool
    private let confirmationWindow: Duration
    private let defaults: UserDefaults
    private var assertion = IOPMAssertionID(kIOPMNullAssertionID)
    private var activity: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var unconfirmedRequest: ContinuousClock.Instant?
    private var sleepDate: Date?
    private(set) var deadline: DispatchTime?
    private(set) var error: String?
    var onChange: (() -> Void)?

    var schedule: SleepSchedule? {
        guard let deadline, let sleepDate else { return nil }
        return SleepSchedule(deadline: deadline, date: sleepDate)
    }

    /// No timer, unanswered sleep request, or error.
    var isIdle: Bool { deadline == nil && unconfirmedRequest == nil && error == nil }

    /// When macOS last confirmed a sleep that Bedtime requested.
    var lastSleep: Date? { defaults.object(forKey: Self.receiptKey) as? Date }

    init(
        requestSleep: @escaping () -> String? = sleepNow,
        checkConnection: @escaping () -> String? = checkPowerConnection,
        assertionIsHeld: @escaping (IOPMAssertionID) -> Bool = isHeld,
        confirmationWindow: Duration = .seconds(15),
        defaults: UserDefaults = .standard
    ) {
        self.requestSleep = requestSleep
        self.checkConnection = checkConnection
        self.assertionIsHeld = assertionIsHeld
        self.confirmationWindow = confirmationWindow
        self.defaults = defaults
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil
        )
    }

    func start(for duration: DispatchTimeInterval) {
        arm(until: .now() + duration)
    }

    /// Wins over an expiry that hasn’t requested sleep yet; does nothing once the timer has ended.
    func extend() {
        guard let deadline, schedule?.canExtend == true else { return }
        arm(until: deadline + .seconds(extensionMinutes * 60))
    }

    private func arm(until deadline: DispatchTime) {
        unconfirmedRequest = nil
        if assertion == kIOPMNullAssertionID {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let result = IOPMAssertionCreateWithName(
                assertionType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Bedtime timer" as CFString, &id
            )
            guard result == kIOReturnSuccess else {
                return failToArm("Couldn’t prevent idle system sleep (\(hex(result))).")
            }
            assertion = id
        }
        guard assertionIsHeld(assertion) else {
            return failToArm("macOS isn’t holding Bedtime’s request to stay awake.")
        }
        if let failure = checkConnection() { return failToArm(failure) }
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Run the Bedtime timer"
            )
        }

        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: deadline)
        // Service the deadline even while AppKit is tracking a menu or showing a modal.
        timer.setEventHandler { @Sendable [weak self, weak timer] in
            onMainRunLoop { [weak self, weak timer] in
                guard let self, let timer, self.timer === timer else { return }
                self.expire()
            }
        }
        self.deadline = deadline
        self.timer = timer
        updateSleepDate()
        error = nil
        timer.resume()
        onChange?()
    }

    private func failToArm(_ reason: String) {
        cancel()
        report("No timer is set. \(reason)")
    }

    private func expire() {
        cancel()
        let request = ContinuousClock.now
        if let failure = requestSleep() {
            report([error, failure].compactMap { $0 }.joined(separator: "\n"))
            return
        }
        unconfirmedRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + confirmationWindow / .seconds(1)) { [weak self] in
            guard let self, self.unconfirmedRequest == request else { return }
            self.unconfirmedRequest = nil
            self.report(Self.unconfirmedError)
        }
    }

    /// The deadline is monotonic, so its wall-clock time moves when the system clock is changed.
    func updateSleepDate() {
        guard let deadline else { return }
        sleepDate = .now + max(0, Double(deadline.uptimeNanoseconds) - Double(DispatchTime.now().uptimeNanoseconds)) / 1e9
    }

    func dismissError() {
        error = nil
        onChange?()
    }

    func cancel() {
        unconfirmedRequest = nil
        timer?.cancel()
        timer = nil
        deadline = nil
        sleepDate = nil
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        if releaseAssertion() { onChange?() }
    }

    private func willSleep() {
        // ContinuousClock counts time asleep, so a notification delivered after waking is too late to match.
        if let request = unconfirmedRequest,
           ContinuousClock.now - request < confirmationWindow {
            defaults.set(Date.now, forKey: Self.receiptKey)
        }
        if error == Self.unconfirmedError { error = nil }
        cancel()
    }

    @objc private nonisolated func systemWillSleep(_: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { willSleep() }
        } else {
            onMainRunLoop { [weak self] in self?.willSleep() }
        }
    }

    private func releaseAssertion() -> Bool {
        guard assertion != kIOPMNullAssertionID else { return true }
        let result = IOPMAssertionRelease(assertion)
        // macOS returns kIOReturnBadArgument for an assertion it has already dropped.
        guard [kIOReturnSuccess, kIOReturnNotFound, kIOReturnBadArgument].contains(result) else {
            report("Couldn’t release the idle sleep assertion (\(hex(result))).")
            return false
        }
        assertion = IOPMAssertionID(kIOPMNullAssertionID)
        return true
    }

    private func report(_ message: String) {
        error = message
        Logger(subsystem: "local.bedtime", category: "Power").error("\(message, privacy: .public)")
        onChange?()
    }
}

@MainActor
final class BedtimeController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate, NSMenuItemValidation {
    private let session: Session
    private let updater: Updater
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let popoverForm = DurationForm()
    private let windowForm = DurationForm()
    private var popoverHost: NSHostingController<TimerPopover>?
    private var windowHost: NSHostingController<TimerPopover>?
    private var mainWindow: NSWindow?
    private let quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    private var displaysAsleep = false
    private var announcedError: String?
    private(set) var minuteTimer: Timer?

    init(session: Session = Session(), updater: Updater = Updater()) {
        self.session = session
        self.updater = updater
        super.init()
        updater.canRestart = { [weak self] in self?.isQuiet == true }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        popover.behavior = .transient
        popover.delegate = self
        status.button?.title = "Bedtime"
        status.button?.imagePosition = .imageLeading
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        session.onChange = { [weak self] in
            self?.updatePresentation()
            self?.updater.restartWhenIdle()
        }
        updater.onChange = { [weak self] in self?.refreshViews() }
        updatePresentation()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(visibilityChanged),
                           name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
                     NSLocale.currentLocaleDidChangeNotification] {
            center.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displaysDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        if CommandLine.arguments.contains(relaunchArgument) { updater.checkIfDue() } else { showMainWindow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector?, tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            menu.addItem(item)
        }
        if let schedule = session.schedule {
            add("Sleep scheduled: \(schedule.localTime)", nil)
            add("Extend \(extensionMinutes) Minutes", schedule.canExtend ? #selector(extendFromDock) : nil)
            add("Cancel Timer", #selector(cancelTimer))
        } else {
            add("Sleep in", nil)
            for minutes in presetMinutes { add(shortDuration(minutes), #selector(startFromDock), tag: minutes) }
        }
        return menu
    }

    @objc private func startFromDock(_ item: NSMenuItem) {
        startTimer(minutes: item.tag)
        if session.error != nil { showMainWindow() }
    }

    @objc private func extendFromDock() {
        extendTimer()
        if session.error != nil { showMainWindow() }
    }

    private func startTimer(minutes: Int) {
        session.start(for: .seconds(minutes * 60))
        if let schedule = session.schedule { announce("Sleep scheduled for \(schedule.localTime).") }
    }

    private func extendTimer() {
        let previous = session.deadline
        session.extend()
        if let schedule = session.schedule, session.deadline != previous {
            announce("Timer extended. Sleep scheduled for \(schedule.localTime).")
        }
    }

    @objc private func cancelTimer() {
        guard session.deadline != nil else { return }
        session.cancel()
        if session.error == nil { announce("Timer canceled.") }
    }

    private func announce(_ message: String) {
        var text = AttributedString(message)
        text.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(text).post()
    }

    private var isOnScreen: Bool {
        !displaysAsleep && [mainWindow, popoverHost?.view.window].contains {
            $0?.isVisible == true && $0?.occlusionState.contains(.visible) == true
        }
    }

    @objc private func displaysDidSleep() {
        displaysAsleep = true
        visibilityChanged()
    }

    @objc private func displaysDidWake() {
        displaysAsleep = false
        visibilityChanged()
        updater.checkIfDue()
    }

    /// No timer, request, or error, and nothing of Bedtime’s open, hidden, or in the Dock. A custom
    /// duration can only be typed in an open window or popover. Waking the display tries again.
    var isQuiet: Bool {
        session.isIdle && !displaysAsleep && !NSApp.isHidden && !popover.isShown && !NSApp.windows.contains {
            $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized)
        }
    }

    // Closing something that wasn’t visible, such as on a locked screen, changes no occlusion state.
    func windowWillClose(_ notification: Notification) { restartAfterClosing() }

    func popoverDidClose(_ notification: Notification) { restartAfterClosing() }

    private func restartAfterClosing() {
        onMainRunLoop { [weak self] in self?.updater.restartWhenIdle() }
    }

    @objc private func checkForUpdates() { updater.checkNow() }

    @objc private func toggleAutomaticUpdates() { updater.isAutomatic.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutomaticUpdates) { item.state = updater.isAutomatic ? .on : .off }
        return true
    }

    @objc private func visibilityChanged() {
        if isOnScreen { refreshViews() } else { stopMinuteTimer() }
        updater.restartWhenIdle()
    }

    @objc private nonisolated func clockChanged() {
        onMainRunLoop { [weak self] in
            self?.session.updateSleepDate()
            self?.updatePresentation()
        }
    }

    private func stopMinuteTimer() {
        minuteTimer?.invalidate()
        minuteTimer = nil
    }

    /// Shows the current state, then waits for the displayed minute to change, only while someone can see it.
    private func refreshViews() {
        if popover.isShown { popoverHost?.rootView = timerView(inPopover: true) }
        windowHost?.rootView = timerView(inPopover: false)
        stopMinuteTimer()
        guard isOnScreen, let deadline = session.deadline else { return }
        let seconds = remainingSeconds(until: deadline)
        guard seconds > 0 else { return }
        let timer = Timer(timeInterval: Double((seconds - 1) % 60) + 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshViews() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        let wasIdle = session.isIdle
        session.cancel()
        updater.installOnQuit(allowed: wasIdle)
    }

    @objc private func showMainWindow() {
        updater.checkIfDue()
        if popover.isShown { popover.performClose(nil) }
        if mainWindow == nil {
            let host = NSHostingController(rootView: timerView(inPopover: false))
            let window = NSWindow(contentViewController: host)
            window.title = "Bedtime"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(host.view.fittingSize)
            window.center()
            windowHost = host
            mainWindow = window
        }
        guard let window = mainWindow else { return }
        if !window.isVisible { windowForm.reset() }
        refreshViews()
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = status.button else { return }
        updater.checkIfDue()
        popoverForm.reset()
        if popoverHost == nil {
            let controller = NSHostingController(rootView: timerView(inPopover: true))
            popoverHost = controller
            popover.contentViewController = controller
        } else {
            popoverHost?.rootView = timerView(inPopover: true)
        }
        if let popoverHost { popover.contentSize = popoverHost.view.fittingSize }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popoverHost?.view.window?.makeKey()
    }

    private func timerView(inPopover: Bool) -> TimerPopover {
        TimerPopover(
            schedule: session.schedule,
            powerError: session.error,
            lastSleep: session.lastSleep,
            start: { [weak self] in self?.startTimer(minutes: $0) },
            extend: { [weak self] in self?.extendTimer() },
            cancel: { [weak self] in self?.cancelTimer() },
            update: updater.status,
            openReleasesPage: { [weak self] in self?.updater.openReleasesPage() },
            dismissError: { [weak self] in self?.session.dismissError() },
            quit: inPopover ? { NSApp.terminate(nil) } : nil,
            resize: { [weak self] in self?.resize($0, inPopover: inPopover) },
            form: inPopover ? popoverForm : windowForm
        )
    }

    private func resize(_ size: NSSize, inPopover: Bool) {
        if inPopover {
            if popover.isShown, popover.contentSize != size { popover.contentSize = size }
        } else if let window = mainWindow, window.contentRect(forFrameRect: window.frame).size != size {
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: window.isVisible)
        }
    }

    private func installMainMenu() {
        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        let menu = NSMenu()
        func addMenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let entry = NSMenuItem()
            let submenu = NSMenu(title: title)
            items.forEach(submenu.addItem)
            entry.submenu = submenu
            menu.addItem(entry)
            return submenu
        }
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        let check = item("Check for Updates…", #selector(checkForUpdates))
        let automatic = item("Update Automatically", #selector(toggleAutomaticUpdates))
        check.target = self
        automatic.target = self
        _ = addMenu("Bedtime", [
            item("About Bedtime", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), check, automatic, .separator(),
            item("Hide Bedtime", #selector(NSApplication.hide(_:)), "h"), hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            quitItem
        ])
        _ = addMenu("Edit", [
            item("Undo", NSSelectorFromString("undo:"), "z"),
            item("Redo", NSSelectorFromString("redo:"), "Z"), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a")
        ])
        let show = item("Show Bedtime", #selector(showMainWindow), "1")
        show.target = self
        NSApp.windowsMenu = addMenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), .separator(),
            show, item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        ])
        NSApp.mainMenu = menu
    }

    private func updatePresentation() {
        let symbol: String
        let label: String
        if session.error != nil {
            symbol = "exclamationmark.triangle"
            label = "Bedtime: timer error"
        } else if let schedule = session.schedule {
            symbol = "moon.fill"
            label = "Bedtime: sleep scheduled for \(schedule.localTime)"
        } else {
            symbol = "moon"
            label = "Bedtime: no timer set"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        status.button?.image = image
        status.button?.toolTip = label
        status.button?.setAccessibilityLabel(label)
        quitItem.title = quitTitle(armed: session.deadline != nil)
        if let error = session.error, error != announcedError { announce("Timer error. \(error)") }
        announcedError = session.error
        refreshViews()
    }
}

@main
struct Bedtime {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--self-check"] {
            runSelfChecks()
            return
        }
        let app = NSApplication.shared
        let controller = BedtimeController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
