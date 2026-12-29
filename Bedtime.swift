import AppKit
import IOKit.pwr_mgt
import OSLog
import SwiftUI

private let assertionType = "PreventUserIdleSystemSleep"

func customMinutes(_ input: String) -> Int? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.utf8.allSatisfy({ (48...57).contains($0) }),
          let minutes = Int(text), (1...1440).contains(minutes) else { return nil }
    return minutes
}

func remainingSeconds(until deadline: DispatchTime, now: DispatchTime = .now()) -> Int {
    let end = deadline.uptimeNanoseconds
    let current = now.uptimeNanoseconds
    guard current < end else { return 0 }
    return Int((end - current - 1) / 1_000_000_000 + 1)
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

private func onMainRunLoop(_ work: @escaping @MainActor @Sendable () -> Void) {
    let runLoop = CFRunLoopGetMain()
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated { work() }
    }
    CFRunLoopWakeUp(runLoop)
}

@MainActor
final class Session: NSObject {
    private let requestSleep: () -> String?
    private var assertion = IOPMAssertionID(kIOPMNullAssertionID)
    private var activity: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private(set) var deadline: DispatchTime?
    private(set) var error: String?
    var onChange: (() -> Void)?

    init(requestSleep: @escaping () -> String? = sleepNow) {
        self.requestSleep = requestSleep
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil
        )
    }

    func start(for duration: DispatchTimeInterval) {
        if timer == nil {
            guard releaseAssertion() else { return }
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let result = IOPMAssertionCreateWithName(
                assertionType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Bedtime timer" as CFString, &id
            )
            guard result == kIOReturnSuccess else {
                report("Couldn’t prevent idle system sleep (\(hex(result))).")
                return
            }
            assertion = id
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Run the Bedtime timer"
            )
        }

        timer?.cancel()
        let deadline = DispatchTime.now() + duration
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: deadline)
        // Service the deadline even while AppKit is tracking a menu or showing a modal.
        timer.setEventHandler { @Sendable [weak self, weak timer] in
            onMainRunLoop { [weak self, weak timer] in
                guard let self, let timer, self.timer === timer else { return }
                self.cancel()
                if let failure = self.requestSleep() {
                    self.report([self.error, failure].compactMap { $0 }.joined(separator: "\n"))
                }
            }
        }
        self.deadline = deadline
        self.timer = timer
        error = nil
        timer.resume()
        onChange?()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        deadline = nil
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        if releaseAssertion() { onChange?() }
    }

    @objc private nonisolated func systemWillSleep(_: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { cancel() }
        } else {
            onMainRunLoop { [weak self] in self?.cancel() }
        }
    }

    private func releaseAssertion() -> Bool {
        guard assertion != kIOPMNullAssertionID else { return true }
        let result = IOPMAssertionRelease(assertion)
        guard result == kIOReturnSuccess || result == kIOReturnNotFound else {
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
final class BedtimeController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let session = Session()
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let popoverForm = DurationForm()
    private let windowForm = DurationForm()
    private var popoverHost: NSHostingController<TimerPopover>?
    private var windowHost: NSHostingController<TimerPopover>?
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        popover.behavior = .transient
        status.button?.title = "Bedtime"
        status.button?.imagePosition = .imageLeading
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        session.onChange = { [weak self] in self?.updatePresentation() }
        updatePresentation()
        showMainWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        windowHost?.rootView = timerView(inPopover: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.cancel()
    }

    @objc private func showMainWindow() {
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
            schedule: session.deadline.map { SleepSchedule(deadline: $0) },
            powerError: session.error,
            start: { [weak self] minutes in self?.session.start(for: .seconds(minutes * 60)) },
            cancel: { [weak self] in self?.session.cancel() },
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
        _ = addMenu("Bedtime", [
            item("About Bedtime", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
            item("Hide Bedtime", #selector(NSApplication.hide(_:)), "h"), hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            item("Quit Bedtime", #selector(NSApplication.terminate(_:)), "q")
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
        } else if session.deadline != nil {
            symbol = "moon.fill"
            label = "Bedtime: sleep scheduled"
        } else {
            symbol = "moon"
            label = "Bedtime: no timer set"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        status.button?.image = image
        status.button?.toolTip = label
        status.button?.setAccessibilityLabel(label)
        if popover.isShown { popoverHost?.rootView = timerView(inPopover: true) }
        windowHost?.rootView = timerView(inPopover: false)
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
