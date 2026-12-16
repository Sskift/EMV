import Foundation

/// Keep the two different length thresholds for an accessibility label and
/// an unfinished utterance. Partial transcripts are deliberately stricter.
public enum ScreenText {
  private static let privateWords = Literals([
    "密码", "验证码", "口令", "密钥", "password", "secret", "sk-", "api key", "apikey", "bearer ",
    "passcode",
  ])
  public static func isPrivate(_ name: String) -> Bool {
    name.count > 120 || name.contains("@") || name.contains("://")
      || privateWords.found(in: name.lowercased())
      || credentialLike(name, digits: 8, token: 28)
  }

  // Equivalent to testing the two ASCII runs with a regular expression.
  // Count UTF-8 bytes directly, with non-ASCII bytes breaking both runs.
  static func credentialLike(_ text: String, digits limit: Int, token: Int) -> Bool {
    var digits = 0
    var run = 0
    for c in text.utf8 {
      let numeric = (48...57).contains(c)
      digits = numeric ? digits + 1 : 0
      if numeric || (65...90).contains(c) || (97...122).contains(c) || c == 95 || c == 45 {
        run += 1
      } else {
        run = 0
      }
      if digits >= limit || run >= token {
        if Literals.basic(text) { return true }
        // Swift String.range rejects the end of a match inside a grapheme,
        // e.g. an ASCII e followed by a combining accent. Retain the original
        // matching behavior for those rare non-basic strings.
        let pattern = "[a-zA-Z0-9_-]{\(token),}|[0-9]{\(limit),}"
        return text.range(of: pattern, options: .regularExpression) != nil
      }
    }
    return false
  }
}
