import Foundation
import LocalAuthentication
import Security
import VoiceCore

/// An application never needs to open an authentication panel on launch.
/// The legacy file keychain and data-protection keychain have different ways
/// of forbidding interactive authentication. We use both, in this process only.
enum Vault {
  static let service = "io.github.sskift.EMV"
  static let asr = "speech.volcengine"
  static func modelAccount(_ url: String) -> String { "planner@" + url }

  private static func slot(_ account: String) -> String { "keyRef.2." + account }
  static func configured(_ account: String) -> Bool {
    UserDefaults.standard.string(forKey: slot(account)) != nil
  }
  private static func query(_ ref: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: ref,
    ]
  }
  @available(macOS, deprecated: 10.10)
  private static func suppressLegacyUI() -> Bool {
    SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
  }
  private static func noninteractive() throws -> LAContext {
    guard suppressLegacyUI() else { throw Problem("无法静默访问钥匙串，未发起认证") }
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }
  static func get(_ account: String) throws -> String {
    // No probing for old ad-hoc binaries' credentials. The only preference
    // stored is an opaque account reference created when settings are saved.
    guard let ref = UserDefaults.standard.string(forKey: slot(account)) else { return "" }
    var q = query(ref)
    q[kSecReturnData as String] = true
    q[kSecUseAuthenticationContext as String] = try noninteractive()
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    guard status == errSecSuccess, let d = result as? Data,
      let value = String(data: d, encoding: .utf8)
    else { throw Problem("凭据不可用，请在模型设置里重新保存。未请求系统认证。") }
    return value
  }
  static func put(_ secret: String, for account: String) throws {
    let clean = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.utf8.count >= 8, clean.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
      throw Problem("请检查 Key 是否完整")
    }
    let context = try noninteractive()
    let attrs: [String: Any] = [kSecValueData as String: Data(clean.utf8)]
    // An ad-hoc upgrade can permit SecItemUpdate on the old identifier
    // while denying a later read. Never write to an unreadable entry.
    if let ref = UserDefaults.standard.string(forKey: slot(account)),
      (try? get(account)) != nil
    {
      var current = query(ref)
      current[kSecUseAuthenticationContext as String] = context
      let status = SecItemUpdate(current as CFDictionary, attrs as CFDictionary)
      if status == errSecSuccess { return }
      // Never change the ACL of an entry created by an older binary.
      guard
        [errSecItemNotFound, errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled]
          .contains(status)
      else { throw Problem("未能保存凭据（\(status)）") }
    }
    let ref = (account == asr ? "speech." : "planner.") + UUID().uuidString
    var add = query(ref).merging(attrs) { $1 }
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    add[kSecUseAuthenticationContext as String] = context
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { throw Problem("未能静默保存凭据（\(status)）") }
    UserDefaults.standard.set(ref, forKey: slot(account))
    UserDefaults.standard.synchronize()
  }
}
