import Foundation
import VoiceCore

func checkExplicitSequence() throws {
  func plan(_ text: String) throws -> ExplicitSequence {
    guard case .desktop(let phrase, nil, nil) = RequestRouter.classify(text),
      let sequence = try ExplicitSequence.parse(phrase)
    else { throw Problem("Expected a desktop sequence: \(text)") }
    return sequence
  }

  let first = Target(1, "File", "AXMenuItem", .zero)
  let second = Target(2, "Export", "AXButton", .zero)
  let targets = [first, second]
  for text in [
    "First click the File menu item, then click the Export button.",
    "Click menu item File, then click button Export.",
    "Please click on the \"File\" menu item and then click on the \"Export\" button.",
    "先点击“File”菜单项，然后点击“Export”按钮。",
    "请先点击 File，再点击 Export。", "点「File」，接着点「Export」。",
    "点击菜单项 File 并点击按钮 Export",
  ] {
    let seq = try plan(text)
    equal(seq.steps.map(\.label), ["File", "Export"])
    try seq.preflight(in: [first], checked: [:])
    equal(try seq.action(at: 0, in: [first], checked: [:]), .click(1))
    // Reacquire the label and ID in the newly observed view.
    let replacement = Target(47, "Export", "AXButton", .zero)
    equal(try seq.action(at: 1, in: [replacement], checked: [:]), .click(47))
    expectError(try seq.action(at: 1, in: [first], checked: [:]))
    expectError(try seq.action(at: 2, in: targets, checked: [:]))
  }
  let role = try plan("Click menu item File then click button Export")
  expectError(try role.preflight(in: [first, Target(4, "Export", "AXLink", .zero)], checked: [:]))
  expectError(
    try role.preflight(in: targets + [Target(3, "EXPORT", "AXButton", .zero)], checked: [:]))
  expectError(try role.preflight(in: [Target(1, "Fi le", "AXMenuItem", .zero)], checked: [:]))
  expectError(
    try role.action(at: 0, in: targets + [Target(1, "Other", "AXLink", .zero)], checked: [:]))
  let link = try plan("Click the link \"Account\", then click the \"Billing\" tab.")
  equal(link.steps.map(\.role), ["AXLink", "AXTab"])
  let tabs = [Target(2, "Account", "AXLink", .zero), Target(4, "Billing", "AXTab", .zero)]
  try link.preflight(in: tabs, checked: [:])
  equal(try link.action(at: 1, in: tabs, checked: [:]), .click(4))
  let sensitive = try plan("点击“保存”按钮，然后点击“确定”按钮")
  equal(sensitive.steps.map(\.requiresApproval), [true, true])
  expectError(try sensitive.preflight(in: [Target(1, "保存", "AXButton", .zero)], checked: [:]))

  let form = [
    Target(2, "提醒", "AXCheckBox", .zero),
    Target(4, "日历", "AXCheckBox", .zero),
    Target(6, "完成", "AXButton", .zero),
  ]
  for text in [
    "请先勾选提醒、日历并点击完成", "勾选“提醒”和“日历”，再点击“完成”按钮。",
    "勾选提醒，然后勾选日历，接着点击完成", "选中提醒、日历后点击完成",
    "Check the “提醒” checkbox and check the “日历” checkbox, then click 完成.",
    "Select 提醒, 日历 and click 完成.",
  ] {
    let seq = try plan(text)
    equal(seq.steps.map(\.selection), [true, true, false])
    equal(seq.steps.map(\.requiresApproval), [false, false, true])
    try seq.preflight(in: form, checked: [2: false, 4: true])
    expectError(try seq.preflight(in: form, checked: [2: false]))
    expectError(try seq.preflight(in: Array(form.dropLast()), checked: [2: false, 4: true]))
    equal(try seq.action(at: 0, in: form, checked: [2: false, 4: true]), .click(2))
    isNil(try seq.action(at: 0, in: form, checked: [2: true, 4: false]))
    isNil(try seq.action(at: 1, in: form, checked: [2: true, 4: true]))
    expectError(try seq.action(at: 1, in: form, checked: [2: false, 4: false]))
    expectError(try seq.action(at: 2, in: form, checked: [2: true]))
    expectError(try seq.action(at: 2, in: form, checked: [2: true, 4: false]))
    equal(try seq.action(at: 2, in: form, checked: [2: true, 4: true]), .click(6))
  }
  for sentence in ["勾选提醒并提交", "选择提醒后提交", "Check 提醒 and submit", "Select 提醒, then save."] {
    let formAction = try plan(sentence)
    equal(formAction.steps.count, 2)
    equal(formAction.steps.last?.role, "AXButton")
    yes(formAction.steps.last?.requiresApproval == true)
  }
  let option = try plan("Select West and click Go.")
  yes(option.steps[1].requiresApproval)
  let radio = [
    Target(1, "West", "AXRadioButton", .zero), Target(3, "East", "AXRadioButton", .zero),
    Target(5, "Go", "AXButton", .zero),
  ]
  try option.preflight(in: radio, checked: [1: false])
  equal(try option.action(at: 0, in: radio, checked: [1: false]), .click(1))
  let conflict = try plan("Select West, East and click Go")
  expectError(try conflict.preflight(in: radio, checked: [1: false, 3: false]))
  let wrong = try plan("Check West and click Go")
  expectError(try wrong.preflight(in: radio, checked: [1: false]))

  let limit = try plan("Click A then click B then click C then click D then click E")
  equal(limit.steps.count, 5)
  for text in [
    "Click File", "选择上海", "点一下设置", "输入点击 A，然后点击 B", "查看所有任务，然后点今天",
    "点击“甲然后点击乙”", "Click on the link \"A, then click B\".", "Don't click File then click Export",
  ] {
    isNil(try ExplicitSequence.parse(text))
  }
  for text in [
    "Click A then click B then click C then click D then click E then click F",
    "Select nothing and click Submit.", "Select A and click Submit then click Confirm.",
    "Select A, a and click Submit", "Click A then click button A", "Select A, , B and click Submit",
    "Click File then click Export or Save", "Click File then don't click Export",
    "Click File, then click", "Click on 1 then click File", "Click button File then click it",
    "点击甲，然后别点击乙", "点击甲，然后点击乙吗？", "点击甲然后点击甲", "点击甲然后点击它",
    "点击甲然后输入密码", "点击甲然后点击乙，再点击第三号", "点击甲，然后勾选提醒，再点击提交",
    "点击“甲”然后点击“乙", "点击甲，然后点击全部或者取消", "Click File\nthen click Export",
  ] {
    expectError(try ExplicitSequence.parse(text))
  }
  for text in ["先帮我点一下 File，接下来点 Export。", "先帮我点 File，接下来再点 Export。"] {
    let spoken = try plan(text)
    equal(spoken.steps.map(\.label), ["File", "Export"])
  }

  let both = [
    Target(2, "日历", "AXCheckBox", .zero), Target(3, "通知", "AXCheckBox", .zero),
    Target(4, "Submit", "AXButton", .zero),
  ]
  for text in [
    "把“日历”和“通知”都选上，然后点提交。", "帮我把日历、通知选上，再点击提交。",
    "勾选日历、通知并提交。",
  ] {
    let spoken = try plan(text)
    equal(spoken.steps.map(\.label), ["日历", "通知", "提交"])
    try spoken.preflight(in: both, checked: [2: false, 3: false])
    equal(try spoken.action(at: 2, in: both, checked: [2: true, 3: true]), .click(4))
    yes(spoken.steps[2].requiresApproval)
    expectError(
      try spoken.preflight(
        in: both + [Target(5, "提交", "AXButton", .zero)],
        checked: [2: false, 3: false]))
  }
  let quoted = try plan("选中日历，再点“提交”按钮")
  expectError(try quoted.preflight(in: both, checked: [2: false, 3: false]))
  let single = try plan("选择日历这个选项，接着点一下提交。")
  equal(single.steps.map(\.label), ["日历", "提交"])
  let state = [2: false, 3: false]
  let unchanged: (Int, Int) -> Bool = { $0 == $1 }
  try single.validateTransition(
    at: 1, initial: both, initialChecked: state, current: both,
    checked: [2: true, 3: false], sameElement: unchanged)
  for next in [[2: true, 3: true], [2: true]] {
    expectError(
      try single.validateTransition(
        at: 1, initial: both, initialChecked: state,
        current: both, checked: next, sameElement: unchanged))
  }
  for changed in [2, 3, 4] {
    expectError(
      try single.validateTransition(
        at: 1, initial: both, initialChecked: state,
        current: both, checked: [2: true, 3: false], sameElement: { $0 == $1 && $0 != changed }))
  }
  expectError(
    try single.validateTransition(
      at: 1, initial: both, initialChecked: state,
      current: both + [Target(6, "额外", "AXCheckBox", .zero)],
      checked: [2: true, 3: false, 6: true],
      sameElement: unchanged))
  let free = try plan("先点 File，再点 Export")
  let moved = Target(12, "Export", "AXButton", CGRect(x: 60, y: 80, width: 120, height: 20))
  try free.validateTransition(
    at: 1, initial: targets, initialChecked: [:], current: [moved],
    checked: [:], sameElement: { $0 == 2 && $1 == 12 })
  try free.validateTransition(
    at: 1, initial: [first], initialChecked: [:], current: [moved],
    checked: [:], sameElement: { _, _ in false })
  expectError(
    try free.validateTransition(
      at: 1, initial: targets, initialChecked: [:],
      current: targets, checked: [:], sameElement: { _, _ in false }))
  expectError(
    try free.validateTransition(
      at: 1, initial: targets, initialChecked: [:],
      current: [Target(2, "Export", "AXLink", .zero)], checked: [:], sameElement: unchanged))
  expectError(
    try free.validateTransition(
      at: 1, initial: targets, initialChecked: [:],
      current: targets + [moved], checked: [:], sameElement: unchanged))

}
