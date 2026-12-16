import Foundation
import Security
import VoiceCore

enum Vault {
  static let service = "io.github.sskift.EMV"
  static let asr = "speech.volcengine"
  static func modelAccount(_ url: String) -> String { "planner@" + url }
  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
  static func get(_ account: String) throws -> String {
    var q = query(account)
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return "" }
    guard status == errSecSuccess, let data = result as? Data,
      let secret = String(data: data, encoding: .utf8)
    else {
      throw Problem("无法读取钥匙串 · \(status)")
    }
    return secret
  }
  static func put(_ secret: String, for account: String) throws {
    let clean = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.utf8.count >= 8, clean.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
      throw Problem("请检查 Key 是否完整")
    }
    let q = query(account)
    let attrs: [String: Any] = [kSecValueData as String: Data(clean.utf8)]
    var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      var add = q.merging(attrs) { $1 }
      add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(add as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("无法写入钥匙串 · \(status)") }
  }
}
