import AppKit
import AppleArchive
import CryptoKit
import OSLog
import Security
import System

/// Passed to a copy started by an update, so it comes back without opening its window.
let relaunchArgument = "--updated"
private let releasesPage = URL(string: "https://github.com/developer-az/bedtime-for-mac/releases/latest")!

enum UpdateFailure: Error, Equatable {
    case badSignature, malformed, wrongApp, wrongVersion, tooLarge, wrongSize, wrongHash
    case unpackFailed, installedAppUnreadable, damagedCode, missingArchitecture, unsupportedSystem(String), server(Int), swapFailed(Int32)
}

/// Exactly three numbers, so 1.10 is newer than 1.9 and 1.3 equals 1.3.0.
func versionNumbers(_ text: String) -> [Int]? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { part in
        !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
    }
    guard (1...3).contains(parts.count), numbers.count == parts.count else { return nil }
    return numbers + Array(repeating: 0, count: 3 - numbers.count)
}

func isVersion(_ version: String, newerThan other: String) -> Bool {
    guard let version = versionNumbers(version), let other = versionNumbers(other) else { return false }
    return other.lexicographicallyPrecedes(version)
}

func systemSupports(_ minimum: String) -> Bool {
    guard let minimum = versionNumbers(minimum) else { return false }
    let system = ProcessInfo.processInfo.operatingSystemVersion
    return ![system.majorVersion, system.minorVersion, system.patchVersion].lexicographicallyPrecedes(minimum)
}

/// The signed description of a release. The signature covers every field.
struct Release: Codable, Equatable {
    let app: String
    let version: String
    let minimumSystem: String
    let size: Int
    let sha256: String
}

/// Where updates come from and which key must have signed them. Fixed at compile time.
struct UpdateChannel: Sendable {
    static let maximumSize = 50_000_000
    static let production = UpdateChannel(
        app: "io.github.developer-az.bedtime",
        publicKey: "VvTP+yk/hU/WZ42g9a9TI/t7GP+eJE4ene9IAlz4SNQ=",
        manifest: URL(string: "https://github.com/developer-az/bedtime-for-mac/releases/latest/download/Bedtime-update.txt")!,
        downloads: URL(string: "https://github.com/developer-az/bedtime-for-mac/releases/download")!
    )

    let app: String
    let publicKey: String
    let manifest: URL
    let downloads: URL

    func archive(for version: String) -> URL {
        downloads.appendingPathComponent("v\(version)/Bedtime-\(version).aar")
    }

    /// A manifest is a Base64 signature, a newline, and the exact JSON bytes that were signed.
    func release(from manifest: Data) throws -> Release {
        guard let newline = manifest.firstIndex(of: 10),
              let signature = Data(base64Encoded: manifest[..<newline]),
              let rawKey = Data(base64Encoded: publicKey) else { throw UpdateFailure.malformed }
        let body = Data(manifest[manifest.index(after: newline)...])
        guard try Curve25519.Signing.PublicKey(rawRepresentation: rawKey).isValidSignature(signature, for: body) else {
            throw UpdateFailure.badSignature
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: body),
              versionNumbers(release.version) != nil, release.size > 0 else { throw UpdateFailure.malformed }
        guard release.app == app else { throw UpdateFailure.wrongApp }
        guard release.size <= Self.maximumSize else { throw UpdateFailure.tooLarge }
        return release
    }
}

/// Checks the download against the signed release before unpacking it, then checks the app inside.
func unpackUpdate(_ data: Data, _ release: Release, into directory: URL) throws -> URL {
    guard data.count == release.size else { throw UpdateFailure.wrongSize }
    guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == release.sha256 else {
        throw UpdateFailure.wrongHash
    }
    let archive = directory.appendingPathComponent("update.aar")
    try data.write(to: archive)
    defer { try? FileManager.default.removeItem(at: archive) }
    guard let file = ArchiveByteStream.fileStream(path: FilePath(archive.path), mode: .readOnly, options: [], permissions: []),
          let plain = ArchiveByteStream.decompressionStream(readingFrom: file),
          let entries = ArchiveStream.decodeStream(readingFrom: plain),
          let output = ArchiveStream.extractStream(extractingTo: FilePath(directory.path), flags: [.ignoreOperationNotPermitted])
    else { throw UpdateFailure.malformed }
    defer {
        try? entries.close()
        try? plain.close()
        try? file.close()
    }
    do {
        _ = try ArchiveStream.process(readingFrom: entries, writingTo: output)
        try output.close()
    } catch { throw UpdateFailure.unpackFailed } // The hash matched, so suspect this Mac’s disk, not the download.
    let app = directory.appendingPathComponent("Bedtime.app")
    try checkApp(app, release)
    return app
}

/// Reads the bundle from disk every time; Bundle would cache what was there before a swap.
func installedInfo(_ app: URL) -> [String: Any]? {
    let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    return data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
}

func checkApp(_ app: URL, _ release: Release) throws {
    guard let info = installedInfo(app), info["CFBundleExecutable"] as? String == "Bedtime" else {
        throw UpdateFailure.malformed
    }
    guard info["CFBundleIdentifier"] as? String == release.app else { throw UpdateFailure.wrongApp }
    guard info["CFBundleShortVersionString"] as? String == release.version else { throw UpdateFailure.wrongVersion }
    let minimum = info["LSMinimumSystemVersion"] as? String ?? ""
    guard systemSupports(minimum) else { throw UpdateFailure.unsupportedSystem(minimum) }

    let executable = app.appendingPathComponent("Contents/MacOS/Bedtime")
    let architectures = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [Int] ?? []
    guard [NSBundleExecutableArchitectureARM64, NSBundleExecutableArchitectureX86_64].allSatisfy(architectures.contains) else {
        throw UpdateFailure.missingArchitecture
    }
    var code: SecStaticCode?
    var requirement: SecRequirement?
    let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString("identifier \"\(release.app)\"" as CFString, [], &requirement) == errSecSuccess,
          SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    else { throw UpdateFailure.damagedCode }
}

func installedVersion(_ app: URL) throws -> String {
    guard let version = installedInfo(app)?["CFBundleShortVersionString"] as? String, versionNumbers(version) != nil else {
        throw UpdateFailure.installedAppUnreadable
    }
    return version
}

/// Atomically exchanges two bundles on one volume. Running it again undoes it.
func exchange(_ first: URL, _ second: URL) throws {
    guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateFailure.swapFailed(errno) }
}

/// Starts the installed copy and waits until it has finished launching, or stops it and returns nil.
@MainActor
func launchUpdatedApp(_ app: URL) async -> NSRunningApplication? {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.arguments = [relaunchArgument]
    guard let new = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration) else { return nil }
    for _ in 0..<100 where !new.isTerminated {
        if new.isFinishedLaunching { return new }
        try? await Task.sleep(for: .milliseconds(100))
    }
    new.forceTerminate()
    return nil
}

@MainActor
final class Updater {
    enum Status: Equatable {
        case none
        case ready(String)
        /// Newer, but this copy can’t be replaced where it is.
        case manual(String)
    }
    private enum Trigger { case automatic, manual, approved }
    private enum Outcome { case current, found(String), ready(String), blocked(String) }

    private static let automaticKey = "automaticUpdates"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let failedKey = "failedUpdate"

    private let channel: UpdateChannel
    private let bundle: URL
    private let defaults: UserDefaults
    private let settleTime: TimeInterval
    private let rescue: URL
    private let launch: @MainActor (URL) async -> NSRunningApplication?
    private var task: Task<Void, Never>?
    private var settleTimer: Timer?
    private var staged: (app: URL, release: Release)?
    private(set) var status = Status.none { didSet { if status != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    /// False while a restart could interrupt someone.
    var canRestart: () -> Bool = { false }

    init(
        channel: UpdateChannel = .production,
        bundle: URL = Bundle.main.bundleURL,
        defaults: UserDefaults = .standard,
        settleTime: TimeInterval = 10,
        rescue: URL = .applicationSupportDirectory.appendingPathComponent("Bedtime"),
        launch: @escaping @MainActor (URL) async -> NSRunningApplication? = launchUpdatedApp
    ) {
        self.channel = channel
        self.bundle = bundle
        self.defaults = defaults
        self.settleTime = settleTime
        self.rescue = rescue
        self.launch = launch
    }

    var isAutomatic: Bool {
        get { defaults.object(forKey: Self.automaticKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Self.automaticKey)
            if newValue {
                checkIfDue()
            } else {
                task?.cancel()
                task = nil
                discard()
                status = .none
            }
        }
    }

    var isDue: Bool {
        guard isAutomatic, task == nil, staged == nil else { return false }
        guard let last = defaults.object(forKey: Self.lastCheckKey) as? Date else { return true }
        return !(0..<86_400).contains(Date.now.timeIntervalSince(last))
    }

    /// Called when Bedtime is opened or the display wakes; there is no repeating timer.
    func checkIfDue() {
        if isDue { check(.automatic) }
    }

    func checkNow() { check(.manual) }

    private func check(_ trigger: Trigger) {
        task?.cancel()
        task = Task {
            do {
                let outcome = try await find(trigger)
                guard !Task.isCancelled else { return }
                defaults.set(Date.now, forKey: Self.lastCheckKey)
                task = nil
                if trigger != .automatic { report(outcome) }
            } catch {
                guard !Task.isCancelled else { return }
                // Being offline doesn’t use up the day’s check.
                if !(error is URLError) { defaults.set(Date.now, forKey: Self.lastCheckKey) }
                task = nil
                Logger(subsystem: "local.bedtime", category: "Update").info("Update check failed: \(error, privacy: .public)")
                if trigger != .automatic { report(error) }
            }
        }
    }

    private func find(_ trigger: Trigger) async throws -> Outcome {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Bedtime", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        // Wi-Fi is often still joining just after the display wakes.
        configuration.waitsForConnectivity = trigger == .automatic
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }

        let release = try channel.release(from: await fetch(channel.manifest, limit: 4096, from: network))
        guard isVersion(release.version, newerThan: try installedVersion(bundle)) else { return .current }
        guard systemSupports(release.minimumSystem) else { throw UpdateFailure.unsupportedSystem(release.minimumSystem) }
        if staged?.release == release { return .ready(release.version) }
        let failedBefore = trigger == .automatic && defaults.string(forKey: Self.failedKey) == release.version
        try Task.checkCancellation()
        guard isReplaceable, !failedBefore else {
            status = .manual(release.version)
            return .blocked(release.version)
        }
        if trigger == .manual, !isAutomatic { return .found(release.version) }

        let data = try await fetch(channel.archive(for: release.version), limit: release.size, from: network)
        // The system’s temporary folder on the app’s own volume, so the exchange can be atomic.
        let directory = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true
        )
        do {
            let app = try await Task.detached { try unpackUpdate(data, release, into: directory) }.value
            try Task.checkCancellation()
            stage(app, release)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return .ready(release.version)
    }

    func stage(_ app: URL, _ release: Release) {
        discard()
        staged = (app, release)
        status = .ready(release.version)
        restartWhenIdle()
    }

    private nonisolated func fetch(_ url: URL, limit: Int, from network: URLSession) async throws -> Data {
        let (bytes, response) = try await network.bytes(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateFailure.server(code) }
        guard response.expectedContentLength <= Int64(limit) else { throw UpdateFailure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateFailure.tooLarge }
            data.append(byte)
        }
        return data
    }

    private var isReplaceable: Bool {
        !bundle.path.contains("/AppTranslocation/")
            && [bundle, bundle.deletingLastPathComponent()].allSatisfy { FileManager.default.isWritableFile(atPath: $0.path) }
    }

    /// Waits a moment after the last window closes, so reopening Bedtime right away isn’t interrupted.
    func restartWhenIdle() {
        guard staged != nil, canRestart() else { return }
        settleTimer?.invalidate()
        // Default mode only: an open menu holds it back.
        settleTimer = Timer.scheduledTimer(withTimeInterval: settleTime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settleTimer = nil
                Task { await self.restart() }
            }
        }
    }

    func restart() async {
        guard canRestart(), let update = swapIn() else { return }
        guard let new = await launch(bundle) else {
            do {
                try exchange(update.app, bundle)
                remove(update.app)
            } catch { keepPrevious(update.app) }
            fail(update)
            return
        }
        remove(update.app)
        // A timer or window opened during the launch keeps this copy; the new one runs next time.
        if canRestart() { NSApp.terminate(nil) } else { new.terminate() }
    }

    /// Quitting is a free moment to install. The next launch is the new version.
    func installOnQuit(allowed: Bool) {
        if allowed, let update = swapIn() { remove(update.app) }
        discard()
    }

    /// Puts the staged app in place and leaves the previous one at the staged path.
    private func swapIn() -> (app: URL, release: Release)? {
        guard let update = staged else { return nil }
        staged = nil
        status = .none
        do {
            // Another copy may have updated this bundle already.
            guard isVersion(update.release.version, newerThan: try installedVersion(bundle)) else {
                remove(update.app)
                return nil
            }
            try checkApp(update.app, update.release)
        } catch {
            // It passed when it was staged, so macOS probably cleaned the temporary folder. Fetch it again.
            log("Discarded a damaged staged update: \(error)")
            remove(update.app)
            defaults.removeObject(forKey: Self.lastCheckKey)
            return nil
        }
        do { try exchange(update.app, bundle) } catch {
            log("Update not installed: \(error)")
            remove(update.app)
            fail(update)
            return nil
        }
        return update
    }

    /// Don’t retry a version that failed here every day; offer the download page instead.
    private func fail(_ update: (app: URL, release: Release)) {
        defaults.set(update.release.version, forKey: Self.failedKey)
        status = .manual(update.release.version)
    }

    /// The previous version couldn’t be swapped back, and it may be the only one that works.
    private func keepPrevious(_ app: URL) {
        let files = FileManager.default
        var home = bundle
        if files.fileExists(atPath: bundle.path) {
            // Out of the temporary folder, which macOS cleans. A copy rescued earlier stays; this move then fails.
            home = rescue.appendingPathComponent("Bedtime.app")
            try? files.createDirectory(at: rescue, withIntermediateDirectories: true)
        }
        do {
            try files.moveItem(at: app, to: home)
            remove(app)
            log("The previous version is at \(home.path)")
        } catch { log("The previous version is still at \(app.path): \(error)") }
    }

    private func log(_ message: String) {
        Logger(subsystem: "local.bedtime", category: "Update").error("\(message, privacy: .public)")
    }

    private func discard() {
        settleTimer?.invalidate()
        settleTimer = nil
        if let staged { remove(staged.app) }
        staged = nil
    }

    private func remove(_ app: URL) {
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
    }

    func openReleasesPage() { NSWorkspace.shared.open(releasesPage) }

    private func report(_ outcome: Outcome) {
        switch outcome {
        case .current:
            show("Bedtime is up to date.", "You have the latest version.")
        case .found(let version):
            show("Bedtime \(version) is available.", "It installs when no timer or window is open, then Bedtime restarts.",
                 button: "Install") { [weak self] in self?.check(.approved) }
        case .ready(let version):
            show("Bedtime \(version) is ready.", "It installs when no timer or window is open, then Bedtime restarts.")
        case .blocked(let version):
            show("Bedtime \(version) is available.", "Bedtime can’t replace this copy itself. Download the new version instead.",
                 button: "Download…") { [weak self] in self?.openReleasesPage() }
        }
    }

    private func report(_ error: Error) {
        switch error {
        case UpdateFailure.unsupportedSystem(let minimum):
            show("The latest Bedtime needs macOS \(minimum) or later.", "This version keeps working.")
        case is URLError, UpdateFailure.server:
            show("Couldn’t check for updates.", "Check your internet connection or try again later.")
        case UpdateFailure.installedAppUnreadable:
            show("Bedtime can’t find its own copy.", "It may have been moved or renamed. Quit and reopen Bedtime, then check again.")
        case is CocoaError, UpdateFailure.unpackFailed:
            show("The update couldn’t be saved.", "Check that your Mac has free space, then try again. This version keeps working.")
        default:
            show("The update couldn’t be verified.", "Nothing was installed. This version keeps working.")
        }
    }

    private func show(_ title: String, _ detail: String, button: String? = nil, action: (() -> Void)? = nil) {
        // From the run loop, not this task, so the main actor keeps running while the alert is open.
        onMainRunLoop {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            if let button { alert.addButton(withTitle: button) }
            alert.addButton(withTitle: button == nil ? "OK" : "Not Now")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { action?() }
        }
    }
}
