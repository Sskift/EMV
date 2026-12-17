import Foundation

/// A fallback for a single, explicit, named pointer command. It cannot plan,
/// choose the first duplicate, approve an operation or synthesize keystrokes.
public enum EnglishCommand {
  private static let roles = [
    "button": "AXButton", "link": "AXLink", "tab": "AXTab", "checkbox": "AXCheckBox",
    "menu item": "AXMenuItem", "radio button": "AXRadioButton", "switch": "AXSwitch",
  ]
  private static let joiners: Set<String> = [
    "and", "or", "then", "not", "dont", "if", "unless", "except", "before", "after",
    "instead", "but", "actually", "wait",
  ]

  public static func route(_ text: String, in targets: [Target]) throws -> Action? {
    guard !targets.isEmpty, let first = text.utf8.first(where: { $0 != 32 }),
      first == UInt8(ascii: "c") || first == UInt8(ascii: "C")
        || first == UInt8(ascii: "p") || first == UInt8(ascii: "P"),
      text.utf16.count <= 256, Router.safeText(text)
    else { return nil }
    let request = text.trimmingCharacters(in: .whitespaces)
    guard let match = request.wholeMatch(
      of: #/(?i)(?:please +)?(click(?: +on)?|point +(?:at|to)) +(?:the +)?(.+?)[.!。！]?/#
    ) else { return nil }
    let click = match.1.lowercased().hasPrefix("click")
    let object = match.2.replacingOccurrences(of: "“", with: "\"")
      .replacingOccurrences(of: "”", with: "\"")
    let label: String
    var requiredRole: String?
    if let quoted = object.wholeMatch(of: #/"([^"]+)"(?: +([a-zA-Z ]+))?/#) {
      label = String(quoted.1)
      if let noun = quoted.2 {
        guard let role = roles[noun.lowercased()] else { return nil }
        requiredRole = role
      }
    } else if let named = object.wholeMatch(of: #/(?i)([a-z ]+?)(?: +label(?:l)?ed)? +"([^"]+)"/#) {
      guard let role = roles[named.1.lowercased()] else { return nil }
      requiredRole = role
      label = String(named.2)
    } else {
      guard object.wholeMatch(of: #/[A-Za-z0-9_+#-]+(?: +[A-Za-z0-9_+#-]+){0,5}/#) != nil,
        joiners.isDisjoint(with: object.lowercased().split(separator: " ").map(String.init))
      else { return nil }
      if let phrase = object.wholeMatch(
        of: #/(?i)(.+?) +(radio button|menu item|button|link|tab|checkbox|switch)/#
      ) {
        // A native label may itself end with a role noun. Require quotes if ambiguous.
        let whole = Router.token(object)
        guard !targets.contains(where: { $0.token == whole }) else { return nil }
        requiredRole = roles[phrase.2.lowercased()]
        label = String(phrase.1)
      } else {
        label = object
      }
    }
    let token = Router.token(label)
    guard !token.isEmpty else { return nil }
    // The host requires a fresh numbered overlay for all ordinal references.
    // Never turn an English wrapper into a way around that check.
    guard Router.number(token) == nil else {
      throw Problem("请先显示编号，再用编号指定控件")
    }
    let direct = (click ? "Click " : "Point at ") + label
    guard let action = try Router.route(direct, in: targets), let id = action.id,
      let target = targets.first(where: { $0.id == id }),
      target.name.compare(label, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    else { return nil }
    guard requiredRole == nil || target.role == requiredRole else {
      throw Problem("控件类型与请求不符，已停止")
    }
    return action
  }
}
