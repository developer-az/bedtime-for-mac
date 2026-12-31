import AppKit
import AppleArchive
import CryptoKit
import System

/// Uses throwaway keys and copies of this app in a temporary folder. No network, and nothing is launched.
@MainActor
func checkUpdates(_ defaults: UserDefaults) {
    for (newer, older) in [("1.3.1", "1.3.0"), ("1.10", "1.9.9"), ("2", "1.99.99")] {
        precondition(isVersion(newer, newerThan: older) && !isVersion(older, newerThan: newer))
    }
    precondition(!isVersion("1.3", newerThan: "1.3.0") && !isVersion("1.3.0", newerThan: "1.3"))
    for invalid in ["", "1.", ".1", "1.2.3.4", "1.3-beta", "v1.3", "+1.3", "1.٣", "99999999999999999999"] {
        precondition(versionNumbers(invalid) == nil && !isVersion(invalid, newerThan: "1.0"), "Accepted version \(invalid)")
    }
    precondition(systemSupports("14.0") && !systemSupports("999.0") && !systemSupports(""))
    print("PASS: update versions compare by number and reject anything else")

    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("bedtime.update-check.\(getpid())")
    defer { try? files.removeItem(at: root) }
    let original = Bundle.main.bundleURL
    guard original.pathExtension == "app" else { preconditionFailure("Run the self-check from Bedtime.app") }

    let key = Curve25519.Signing.PrivateKey()
    let channel = UpdateChannel(
        app: UpdateChannel.production.app, publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
        manifest: original, downloads: original
    )
    func manifest(_ release: Release, by signer: Curve25519.Signing.PrivateKey) -> Data {
        let body = try! JSONEncoder().encode(release)
        return try! signer.signature(for: body).base64EncodedData() + Data("\n".utf8) + body
    }
    func describe(_ data: Data, app: String = channel.app, version: String = "9.0.0", size: Int? = nil) -> Release {
        Release(app: app, version: version, minimumSystem: "14.0", size: size ?? data.count,
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    func folder() -> URL {
        let url = root.appendingPathComponent(UUID().uuidString)
        try! files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func appCopy(_ changes: [String: String] = [:], sign: Bool = true, edit: (URL) -> Void = { _ in }) -> URL {
        let app = folder().appendingPathComponent("Bedtime.app")
        try! files.copyItem(at: original, to: app)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let info = NSMutableDictionary(contentsOf: plist)!
        info["CFBundleShortVersionString"] = "9.0.0"
        info.addEntries(from: changes)
        try! info.write(to: plist)
        edit(app)
        if sign {
            let codesign = Process()
            codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            codesign.arguments = ["--force", "--sign", "-", app.path]
            codesign.standardError = FileHandle.nullDevice
            try! codesign.run()
            codesign.waitUntilExit()
            precondition(codesign.terminationStatus == 0)
        }
        return app
    }
    func expect(_ expected: UpdateFailure, _ work: () throws -> Void) {
        do { try work() } catch {
            precondition(error as? UpdateFailure == expected, "Expected \(expected), got \(error)")
            return
        }
        preconditionFailure("Accepted an update that should fail with \(expected)")
    }

    let release = describe(Data([1]))
    let good = manifest(release, by: key)
    precondition(try! channel.release(from: good) == release)
    expect(.badSignature) { _ = try channel.release(from: manifest(release, by: .init())) }
    expect(.badSignature) { _ = try UpdateChannel.production.release(from: good) }
    let edited = String(decoding: good, as: UTF8.self).replacingOccurrences(of: "9.0.0", with: "9.0.1")
    expect(.badSignature) { _ = try channel.release(from: Data(edited.utf8)) }
    expect(.badSignature) { _ = try channel.release(from: good.dropLast()) }
    expect(.malformed) { _ = try channel.release(from: Data("not an update".utf8)) }
    expect(.malformed) { _ = try channel.release(from: manifest(describe(Data(), version: "9.0-beta", size: 1), by: key)) }
    expect(.wrongApp) { _ = try channel.release(from: manifest(describe(Data([1]), app: "other"), by: key)) }
    expect(.tooLarge) {
        _ = try channel.release(from: manifest(describe(Data(), size: UpdateChannel.maximumSize + 1), by: key))
    }
    print("PASS: update manifests need the right key, unchanged bytes, this app, and a sane size")

    let archive = pack(appCopy())
    let packed = describe(archive)
    precondition(files.fileExists(atPath: try! unpackUpdate(archive, packed, into: folder()).path))
    var tampered = archive
    tampered[tampered.count / 2] ^= 1
    let untouched = folder()
    expect(.wrongHash) { _ = try unpackUpdate(tampered, packed, into: untouched) }
    expect(.wrongSize) { _ = try unpackUpdate(archive.dropLast(), packed, into: untouched) }
    precondition(try! files.contentsOfDirectory(atPath: untouched.path).isEmpty, "Wrote an unverified download")
    let junk = Data("signed, but not an archive".utf8)
    expect(.unpackFailed) { _ = try unpackUpdate(junk, describe(junk), into: folder()) }
    print("PASS: a changed or truncated download is refused before anything is written")

    expect(.wrongVersion) { try checkApp(appCopy(["CFBundleShortVersionString": "8.0.0"]), packed) }
    expect(.wrongApp) { try checkApp(appCopy(["CFBundleIdentifier": "other"]), packed) }
    expect(.unsupportedSystem("999.0")) { try checkApp(appCopy(["LSMinimumSystemVersion": "999.0"]), packed) }
    expect(.damagedCode) { try checkApp(appCopy(sign: false), packed) }
    expect(.missingArchitecture) {
        try checkApp(appCopy { app in
            let executable = app.appendingPathComponent("Contents/MacOS/Bedtime")
            try! firstSlice(of: Data(contentsOf: executable)).write(to: executable)
        }, packed)
    }
    print("PASS: the unpacked app needs the signed version, bundle ID, supported macOS, both architectures, and valid code")

    func version(_ app: URL) -> String { installedInfo(app)!["CFBundleShortVersionString"] as! String }
    func updater(_ installed: URL, launch: @escaping @MainActor (URL) async -> NSRunningApplication?) -> Updater {
        Updater(channel: channel, bundle: installed, defaults: defaults, settleTime: 0, rescue: root.appendingPathComponent("rescue"),
                launch: launch)
    }
    func failedVersion() -> String? { defaults.string(forKey: "failedUpdate") }
    var installed = appCopy(["CFBundleShortVersionString": "8.0.0"])
    var launches = 0
    let rollback = updater(installed) { app in
        launches += 1
        precondition(version(app) == "9.0.0", "Launched before the exchange")
        return nil
    }
    var quiet = false
    rollback.canRestart = { quiet }
    var staged = appCopy()
    rollback.stage(staged, packed)
    spin(0.05)
    precondition(launches == 0 && version(installed) == "8.0.0", "Installed at a bad moment")
    quiet = true
    rollback.restartWhenIdle()
    quiet = false
    spin(0.05)
    precondition(launches == 0 && version(installed) == "8.0.0", "Didn’t recheck before installing")
    quiet = true
    rollback.restartWhenIdle()
    spin(0.3)
    precondition(launches == 1 && version(installed) == "8.0.0", "Didn’t roll back")
    precondition(rollback.status == .manual("9.0.0") && !files.fileExists(atPath: staged.path))
    precondition((try? checkApp(installed, describe(Data([1]), version: "8.0.0"))) != nil, "Rollback damaged the app")
    precondition(failedVersion() == "9.0.0")
    defaults.removeObject(forKey: "failedUpdate")

    // Rolling back can fail too: the installed copy is moved away, or its folder becomes read-only.
    let moved = folder()
    var stranded = appCopy(["CFBundleShortVersionString": "8.0.0"])
    let movedAway = updater(stranded) { app in
        try! files.moveItem(at: app, to: moved.appendingPathComponent("Bedtime.app"))
        return nil
    }
    movedAway.canRestart = { true }
    movedAway.stage(appCopy(), packed)
    spin(0.3)
    precondition(version(stranded) == "8.0.0" && movedAway.status == .manual("9.0.0"), "Lost the previous version")
    let rescued = root.appendingPathComponent("rescue/Bedtime.app")
    // The second time, the installed copy is itself an update that didn’t start, so the first rescue must stay.
    for previous in ["8.0.0", "8.5.0"] {
        stranded = appCopy(["CFBundleShortVersionString": previous])
        let parent = stranded.deletingLastPathComponent().path
        let locked = updater(stranded) { _ in
            try! files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
            return nil
        }
        locked.canRestart = { true }
        staged = appCopy()
        locked.stage(staged, packed)
        spin(0.3)
        try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent)
        precondition(version(stranded) == "9.0.0" && locked.status == .manual("9.0.0"))
        precondition((try? checkApp(rescued, describe(Data([1]), version: "8.0.0"))) != nil, "Lost the previous version")
    }
    precondition(version(staged) == "8.5.0", "Deleted a version that couldn’t be moved")
    precondition(failedVersion() == "9.0.0")
    defaults.removeObject(forKey: "failedUpdate")
    print("PASS: when rolling back fails too, the previous version is put back or kept outside the temporary folder")

    staged = appCopy()
    try! Data("x".utf8).write(to: staged.appendingPathComponent("Contents/Info.plist"))
    let damaged = updater(installed) { _ in preconditionFailure("Launched a damaged update") }
    damaged.stage(staged, packed)
    defaults.set(Date.now, forKey: "lastUpdateCheck")
    damaged.installOnQuit(allowed: true)
    precondition(version(installed) == "8.0.0")
    damaged.canRestart = { true }
    staged = appCopy()
    damaged.stage(staged, packed)
    try! files.removeItem(at: staged.deletingLastPathComponent())
    spin(0.1)
    precondition(version(installed) == "8.0.0" && damaged.status == .none)
    precondition(failedVersion() == nil && damaged.isDue, "A cleaned-up update wasn’t set to download again")
    expect(.installedAppUnreadable) { _ = try installedVersion(staged) }

    let quitting = updater(installed) { _ in preconditionFailure("Launched while quitting") }
    quitting.stage(appCopy(), packed)
    quitting.installOnQuit(allowed: false)
    precondition(version(installed) == "8.0.0")
    quitting.stage(appCopy(), packed)
    quitting.installOnQuit(allowed: true)
    precondition(version(installed) == "9.0.0")
    installed = appCopy(["CFBundleShortVersionString": "9.5.0"])
    let raced = updater(installed) { _ in preconditionFailure("Launched a downgrade") }
    raced.stage(appCopy(), packed)
    raced.installOnQuit(allowed: true)
    precondition(version(installed) == "9.5.0", "Replaced a newer copy")
    print("PASS: updates wait, recheck, exchange in place, roll back, and never replace a newer copy")

    var closes = 0
    installed = appCopy(["CFBundleShortVersionString": "8.0.0"])
    let closing = updater(installed) { _ in
        closes += 1
        return nil
    }
    let session = Session(requestSleep: { preconditionFailure("Update check requested sleep") }, defaults: defaults)
    let controller = BedtimeController(session: session, updater: closing)
    for close in [controller.windowWillClose, controller.popoverDidClose] {
        session.start(for: .seconds(60))
        closing.stage(appCopy(), packed)
        session.cancel()
        spin(0.1)
        let before = closes
        close(Notification(name: .init("closed")))
        spin(0.3)
        precondition(closes == before + 1, "Closing didn’t restart the wait")
    }
    defaults.removeObject(forKey: "lastUpdateCheck")
    print("PASS: a damaged staged update is fetched again, a missing app is an error, and closing restarts the wait")

    checkQuiet(defaults)

    let schedule = updater(installed) { _ in nil }
    precondition(schedule.isAutomatic && schedule.isDue)
    defaults.set(Date.now.addingTimeInterval(-3600), forKey: "lastUpdateCheck")
    precondition(!schedule.isDue)
    defaults.set(Date.now.addingTimeInterval(-90_000), forKey: "lastUpdateCheck")
    precondition(schedule.isDue)
    schedule.isAutomatic = false
    precondition(!schedule.isDue && !updater(installed) { _ in nil }.isAutomatic)
    print("PASS: automatic checks are on by default, at most daily, and stay off when turned off")
}

@MainActor
private func checkQuiet(_ defaults: UserDefaults) {
    _ = NSApplication.shared
    var failure: String?
    let session = Session(requestSleep: { failure }, confirmationWindow: .milliseconds(200), defaults: defaults)
    let controller = BedtimeController(session: session)
    precondition(controller.isQuiet)
    session.start(for: .milliseconds(20))
    precondition(!controller.isQuiet, "An armed timer didn’t hold back a restart")
    spin(0.06)
    precondition(session.deadline == nil && !controller.isQuiet, "A pending sleep request didn’t hold back a restart")
    spin(0.3)
    precondition(session.error != nil && !controller.isQuiet, "An error didn’t hold back a restart")
    session.dismissError()
    failure = "Simulated failure"
    session.start(for: .milliseconds(10))
    spin(0.05)
    precondition(!controller.isQuiet)
    session.dismissError()
    precondition(controller.isQuiet)
    let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.orderFront(nil)
    precondition(!controller.isQuiet, "An open window didn’t hold back a restart")
    window.close()
    precondition(controller.isQuiet)
    print("PASS: a timer, pending request, error, or open window each hold back a restart")
}

private func pack(_ app: URL) -> Data {
    let output = app.deletingLastPathComponent().appendingPathExtension("aar")
    let file = ArchiveByteStream.fileStream(
        path: FilePath(output.path), mode: .writeOnly, options: [.create], permissions: FilePermissions(rawValue: 0o644)
    )!
    let compressed = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: file)!
    let entries = ArchiveStream.encodeStream(writingTo: compressed)!
    try! entries.writeDirectoryContents(
        archiveFrom: FilePath(app.deletingLastPathComponent().path), keySet: ArchiveHeader.FieldKeySet("TYP,PAT,LNK,DAT,MOD")!
    )
    try! entries.close()
    try! compressed.close()
    try! file.close()
    return try! Data(contentsOf: output)
}

/// Cuts the first architecture out of a universal binary, whose header is big-endian.
private func firstSlice(of universal: Data) -> Data {
    func field(_ index: Int) -> Int { universal[(index * 4)..<(index * 4 + 4)].reduce(0) { $0 << 8 | Int($1) } }
    precondition(field(0) == 0xcafe_babe)
    return Data(universal[field(4)..<(field(4) + field(5))])
}
