import Foundation
import VoiceCore

func checkEnglishCommand() throws {
  try checkChineseCommands()
  let targets = [
    Target(1, "Search", "AXButton", .zero),
    Target(2, "Terms of Service", "AXLink", .zero),
    Target(3, "Workspace #3", "AXTab", .zero),
    Target(4, "精简模式", "AXCheckBox", .zero),
    Target(5, "Send", "AXButton", .zero),
    Target(6, "Export...", "AXMenuItem", .zero),
    Target(7, "A and B", "AXButton", .zero),
  ]
  for (text, expected): (String, Action) in [
    ("Click on Search.", .click(1)),
    ("Click on the Search button.", .click(1)),
    ("Point to the Terms of Service link", .point(2)),
    ("Please click on the “search” button!", .click(1)),
    ("Point to the link \"Terms of Service\".", .point(2)),
    ("Click on the LINK labelled \"Terms of Service\"", .click(2)),
    ("point at Workspace #3", .point(3)),
    ("Click the checkbox labeled “精简模式”。", .click(4)),
    ("click on the “Send” button", .click(5)),
    ("Point at the menu item “Export...”", .point(6)),
    ("Click on the \"A and B\" button.", .click(7)),
  ] {
    equal(try EnglishCommand.route(text, in: targets), expected)
  }
  yes(Router.requiresApproval(targets[4].name))
  for text in [
    "Click the button.", "Do not click Search", "Click on Search?", "Click on Search, then Send.",
    "Click on A and B", "Click on Search unless disabled", "Click \"Search\" in a dialog",
    "Click on \"Export\"", "Click on \"Se arch\"",
    "Select Search", "Please click on the \"Send\" button and click on Search.",
    "Click on \"Search\"\nSend", "Please open Search", "Click on “Search", "Click the “ ” button",
  ] {
    isNil(try EnglishCommand.route(text, in: targets))
  }
  isNil(try EnglishCommand.route("Click on Search.", in: []))
  expectError(try EnglishCommand.route("Click the link \"Search\"", in: targets))
  for text in ["Click on 2", "Click on “2”", "Point to the “二号” button"] {
    expectError(try EnglishCommand.route(text, in: targets + [Target(9, "2", "AXButton", .zero)]))
  }
  let suffix = targets + [Target(9, "Search button", "AXButton", .zero)]
  isNil(try EnglishCommand.route("Click on the Search button.", in: suffix))
  equal(try EnglishCommand.route("Click on “Search button”.", in: suffix), .click(9))
  let more = targets + [Target(8, "search", "AXButton", .zero)]
  expectError(try EnglishCommand.route("Click the “Search” button", in: more))
}
