import Foundation
import Security
import VoiceCore

/// Run only via scripts/check-vault.sh. No application service or real key.
@main enum SilentCheck {
  static let fixture = "nonsecret-EMV-vault-fixture"
  static let account = "test." + Vault.service
  static let preference = "keyRef.2." + account

  static func main() {
    guard Vault.service.hasPrefix("io.github.sskift.EMV.Test.") else { exit(10) }
    defer {
      UserDefaults.standard.removeObject(forKey: preference)
      UserDefaults.standard.synchronize()
    }
    do {
      if CommandLine.arguments.count == 2 {
        guard let ref = readLine(), ref.hasPrefix("planner."), ref.count == 44 else { exit(11) }
        UserDefaults.standard.set(ref, forKey: preference)
        do {
          _ = try Vault.get(account)
          throw NSError(domain: "Unexpected key access", code: 1)
        } catch is Problem {
          print("PASS Different signer returned a credential error without approval")
        }
      } else {
        try check()
      }
    } catch {
      print("FAIL Private fixture check failed")
      exit(12)
    }
  }

  static func check() throws {
    guard try Vault.get(account) == "" else { throw Problem("Duplicate fixture") }
    try Vault.put(fixture, for: account)
    guard let ref = UserDefaults.standard.string(forKey: preference) else {
      throw Problem("No fixture reference")
    }
    defer {
      let q: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Vault.service,
        kSecAttrAccount as String: ref,
      ]
      if SecItemDelete(q as CFDictionary) != errSecSuccess { exit(13) }
    }
    guard try Vault.get(account) == fixture else { throw Problem("Read failed") }
    try Vault.put(fixture + "2", for: account)
    guard try Vault.get(account) == fixture + "2",
      UserDefaults.standard.string(forKey: preference) == ref
    else { throw Problem("Update failed") }
    let other = Process()
    other.executableURL = Bundle.main.executableURL?.deletingLastPathComponent()
      .appendingPathComponent("other")
    other.arguments = ["denied"]
    let pipe = Pipe()
    other.standardInput = pipe
    try other.run()
    try pipe.fileHandleForWriting.write(contentsOf: Data((ref + "\n").utf8))
    try pipe.fileHandleForWriting.close()
    let deadline = Date().addingTimeInterval(4)
    while other.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
    if other.isRunning {
      other.terminate()
      throw Problem("Blocked on second signer")
    }
    guard other.terminationStatus == 0 else { throw Problem("Unexpected child result") }
    print("PASS Add, silent read, update and readback")
  }
}
