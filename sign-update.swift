// Release signing for Bedtime updates. The private key stays in the login Keychain, and no app may
// read it silently: signing shows one Keychain prompt. Answer Allow, not Always Allow.
//   xcrun swift -suppress-warnings sign-update.swift create-key
//   xcrun swift -suppress-warnings sign-update.swift sign <Info.plist> <Bedtime-x.y.z.aar> <Bedtime-update.txt>
import CryptoKit
import Foundation
import Security

let item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "Bedtime update signing key",
    kSecAttrAccount: "io.github.developer-az.bedtime"
]

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func readKey() -> Curve25519.Signing.PrivateKey? {
    var result: CFTypeRef?
    let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let text = result as? Data, let raw = Data(base64Encoded: text),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("Couldn’t read the update signing key from the Keychain (\(status)).") }
    return key
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "create-key" where arguments.count == 1:
    // An empty list trusts no app, not even this one. Leaving it out would trust every Swift script.
    var access: SecAccess?
    guard SecAccessCreate("Bedtime update signing key" as CFString, [] as CFArray, &access) == errSecSuccess, let access else {
        fail("Couldn’t restrict access to the key. Nothing changed.")
    }
    let key = Curve25519.Signing.PrivateKey()
    // Base64, so Keychain Access can show it for a backup.
    let status = SecItemAdd(item.merging([
        kSecAttrLabel: "Bedtime update signing key", kSecValueData: key.rawRepresentation.base64EncodedData(),
        kSecAttrAccess: access
    ]) { $1 } as CFDictionary, nil)
    guard status != errSecDuplicateItem else { fail("An update signing key already exists. Nothing changed.") }
    guard status == errSecSuccess else { fail("Couldn’t save the key (\(status)).") }
    print("Public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
case "sign" where arguments.count == 4:
    guard let key = readKey() else { fail("No update signing key in the Keychain.", code: 3) }
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    guard try String(contentsOfFile: "Updater.swift", encoding: .utf8).contains("\"\(publicKey)\"") else {
        fail("The Keychain key doesn’t match the public key in Updater.swift.")
    }
    let archive = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    guard let info = NSDictionary(contentsOfFile: arguments[1]),
          let app = info["CFBundleIdentifier"] as? String,
          let version = info["CFBundleShortVersionString"] as? String,
          let minimumSystem = info["LSMinimumSystemVersion"] as? String else { fail("Incomplete Info.plist.") }
    let body = try JSONSerialization.data(withJSONObject: [
        "app": app, "version": version, "minimumSystem": minimumSystem, "size": archive.count,
        "sha256": SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
    ], options: [.sortedKeys])
    let signature = try key.signature(for: body).base64EncodedData()
    try (signature + Data("\n".utf8) + body).write(to: URL(fileURLWithPath: arguments[3]))
default:
    fail("Usage: sign-update.swift create-key | sign <Info.plist> <archive> <output>")
}
