import Foundation
import VoiceCore

/// Preserve the original classification on the fast ASCII/Han path and on
/// labels requiring the canonical Swift string matcher.
func checkPrivacyFilters() {
  func reference(_ name: String) -> Bool {
    let t = name.lowercased()
    return name.count > 120 || name.contains("@") || name.contains("://")
      || [
        "密码", "验证码", "口令", "密钥", "password", "secret", "sk-", "api key", "apikey", "bearer ",
        "passcode",
      ].contains { t.contains($0) }
      || name.range(of: "[a-zA-Z0-9_-]{28,}|[0-9]{8,}", options: .regularExpression) != nil
  }
  func approval(_ label: String) -> Bool {
    let t = Router.token(label)
    return [
      "发送", "发出", "发布", "提交", "确认", "支付", "购买", "转账", "清空", "删除", "移除", "卸载", "同意", "授权", "许可",
      "允许", "安装", "下载", "共享", "分享", "登录", "退出", "关机", "重启", "保存", "覆盖", "订阅", "下单", "上传", "结算",
      "send", "publish", "post", "submit", "confirm", "buy", "order", "pay", "transfer", "delete",
      "remove", "trash", "erase", "allow", "grant", "agree", "subscribe", "install", "share",
      "upload", "save", "purchase", "checkout", "signout", "logout", "close", "关闭",
    ].contains { t.contains($0) }
  }
  let prefix = [
    "", "申请", "e\u{301}", "👨‍👩‍👧", "Ω", "Å", "〈❄︎〉", "한글", "明天。", "αβ／", "ここ", "‼️", "ＡＢＣＤ", "中文\u{200b}",
  ]
  for a in prefix {
    for b in [
      "ＳＡＶＥ", "！发送", "支、付", "ClosE", "tRaSh", "删除", "密钥", "密码", "api key", "passCODE",
      "邮箱@", "http://", "令牌", "BEARER ", "PAＳSWORd", "上传", "SEND", "Ｐ。Ａ。Ｙ", "submit", "send\u{301}",
      "打开", "验证码", "ＡPIKEY", "取消",
    ] {
      let t = a + b + a
      equal(Router.requiresApproval(t), approval(t))
      equal(ScreenText.isPrivate(t), reference(t))
    }
    for n in [3, 4, 7, 8, 9, 23, 24, 26, 27, 28, 29, 119, 120, 121] {
      for c in ["a", "_", "1", "-", "文", "７", "é"] {
        let s = a + String(repeating: c, count: n) + a
        equal(ScreenText.isPrivate(s), reference(s))
        if !a.isEmpty || n > 38 { continue }
        let test = "查看" + s
        let match =
          test.range(of: "[0-9]{4,}|[A-Za-z0-9_-]{24,}", options: .regularExpression) != nil
        equal(Spoken.eligible(test), !match)
      }
    }
  }
}
