import AVFoundation
import AppKit
import SwiftUI
import VoiceCore

private enum EMVColor {
  private static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
  }

  static let accent = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.045, green: 0.40, blue: 0.31, alpha: 1),
    NSColor(srgbRed: 0.43, green: 0.84, blue: 0.70, alpha: 1)))
  static let onAccent = Color(nsColor: dynamic(
    .white, NSColor(srgbRed: 0.025, green: 0.12, blue: 0.09, alpha: 1)))
  static let stop = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.68, green: 0.15, blue: 0.18, alpha: 1),
    NSColor(srgbRed: 0.67, green: 0.22, blue: 0.25, alpha: 1)))
  static let warning = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.53, green: 0.31, blue: 0.025, alpha: 1),
    NSColor(srgbRed: 0.95, green: 0.70, blue: 0.32, alpha: 1)))
  static let ink = Color(nsColor: .labelColor)
  static let secondary = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.335, green: 0.355, blue: 0.370, alpha: 1),
    NSColor(srgbRed: 0.675, green: 0.705, blue: 0.725, alpha: 1)))
  static let window = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.955, green: 0.962, blue: 0.965, alpha: 1),
    NSColor(srgbRed: 0.085, green: 0.093, blue: 0.098, alpha: 1)))
  static let surface = Color(nsColor: dynamic(
    .white, NSColor(srgbRed: 0.135, green: 0.145, blue: 0.151, alpha: 1)))
  static let raised = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.947, green: 0.953, blue: 0.956, alpha: 1),
    NSColor(srgbRed: 0.177, green: 0.188, blue: 0.195, alpha: 1)))
  static let sunken = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.968, green: 0.973, blue: 0.975, alpha: 1),
    NSColor(srgbRed: 0.104, green: 0.113, blue: 0.119, alpha: 1)))
  static let line = Color(nsColor: dynamic(
    NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.12)))
  static let shadow = Color(nsColor: dynamic(
    NSColor.black.withAlphaComponent(0.055), NSColor.black.withAlphaComponent(0.20)))
}

private struct SectionSurface: ViewModifier {
  var padding: CGFloat = 16

  func body(content: Content) -> some View {
    content
      .padding(padding)
      .background(EMVColor.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .stroke(EMVColor.line.opacity(0.85), lineWidth: 0.75))
      .shadow(color: EMVColor.shadow, radius: 9, x: 0, y: 3)
  }
}

private struct FieldSurface: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(EMVColor.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .stroke(EMVColor.line.opacity(0.9), lineWidth: 0.7))
  }
}

private extension View {
  func sectionSurface(padding: CGFloat = 16) -> some View {
    modifier(SectionSurface(padding: padding))
  }

  func fieldSurface() -> some View { modifier(FieldSurface()) }
}

private struct EMVProminentButtonStyle: ButtonStyle {
  var color: Color = EMVColor.accent
  var foreground: Color = EMVColor.onAccent
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(foreground.opacity(isEnabled ? 1 : 0.72))
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .background(
        color.opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.30),
        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .stroke(Color.white.opacity(isEnabled ? 0.10 : 0), lineWidth: 0.6))
      .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

private struct EMVQuietButtonStyle: ButtonStyle {
  var compact = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: compact ? 11 : 12, weight: .medium))
      .foregroundStyle(EMVColor.ink.opacity(isEnabled ? 1 : 0.42))
      .padding(.horizontal, compact ? 9 : 11)
      .padding(.vertical, compact ? 6 : 7)
      .background(
        EMVColor.raised.opacity(configuration.isPressed ? 0.68 : (isEnabled ? 1 : 0.55)),
        in: RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous)
          .stroke(EMVColor.line.opacity(0.85), lineWidth: 0.65))
      .contentShape(RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous))
      .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
  }
}

private struct KeyCap: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.system(size: 10.5, weight: .medium, design: .rounded))
      .foregroundStyle(EMVColor.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(EMVColor.raised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .stroke(EMVColor.line, lineWidth: 0.65))
  }
}

private struct Emblem: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(EMVColor.accent.opacity(0.13))
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(EMVColor.accent.opacity(0.13), lineWidth: 0.8)
      Image(systemName: "waveform")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(EMVColor.accent)
    }
    .frame(width: 42, height: 42)
    .accessibilityHidden(true)
  }
}

private struct VoiceWave: View {
  let listening: Bool
  let meter: Float
  let reduceMotion: Bool

  var body: some View {
    GeometryReader { proxy in
      let barWidth: CGFloat = 2.5
      let spacing: CGFloat = 4
      let count = max(12, Int((proxy.size.width + spacing) / (barWidth + spacing)))
      HStack(spacing: spacing) {
        ForEach(0..<count, id: \.self) { index in
          let position = count > 1 ? Double(index) / Double(count - 1) : 0.5
          let envelope = 0.38 + 0.62 * sin(position * .pi)
          let texture = 0.72 + 0.28 * abs(sin(Double(index) * 0.83))
          let level = min(1, max(0, Double(meter)))
          let height = listening ? 3 + envelope * texture * level * 21 : 3
          Capsule()
            .fill(EMVColor.accent.opacity(listening ? 0.38 + envelope * 0.38 : 0.22))
            .frame(width: barWidth, height: height)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
    .frame(maxWidth: .infinity)
    .frame(height: 24)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: meter)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: listening)
    .accessibilityHidden(true)
  }
}

struct LabButton: NSViewRepresentable {
  let id: Int
  let title: String
  let model: Control
  class Coordinator: NSObject {
    let id: Int
    weak var model: Control?
    init(_ id: Int, _ model: Control) {
      self.id = id
      self.model = model
    }
    @MainActor @objc func tapped() { model?.laboratory(id) }
  }
  func makeCoordinator() -> Coordinator { Coordinator(id, model) }
  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(
      title: title, target: context.coordinator, action: #selector(Coordinator.tapped))
    button.bezelStyle = .rounded
    button.controlSize = .large
    button.font = .systemFont(ofSize: 13, weight: .medium)
    button.setContentHuggingPriority(.defaultLow, for: .horizontal)
    button.setAccessibilityLabel(title)
    model.labButtons[id] = button
    return button
  }
  func updateNSView(_ view: NSButton, context: Context) {
    view.bezelColor = model.labButton == title ? .systemTeal : nil
  }
}

struct Dashboard: View {
  @ObservedObject var c: Control
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var text = ""
  @State private var asr = ""
  @State private var llm = ""
  @State private var microphonePending = false
  @State private var microphoneAsked = false
  @State private var showHistory = false
  @State private var showMetrics = false

  private var microphoneSettings: Bool {
    microphoneAsked || AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined
  }

  /// Only an explicit, visible permission control may trigger the macOS sheet.
  /// Never follow a denial with a second prompt or a jump into System Settings.
  private func microphoneButton() {
    guard !microphonePending else { return }
    c.refresh()
    guard !c.micGranted else { return }
    if microphoneSettings {
      openPrivacy("Microphone")
      return
    }
    microphonePending = true
    microphoneAsked = true
    Task { @MainActor in
      _ = await AVCaptureDevice.requestAccess(for: .audio)
      microphonePending = false
      c.refresh()
      if !c.micGranted { c.message = "麦克风未授权。需要时可点「麦克风设置」" }
    }
  }

  private func status(_ ok: Bool, _ label: String) -> some View {
    HStack(spacing: 6) {
      Circle()
        .fill(ok ? EMVColor.accent : EMVColor.secondary.opacity(0.55))
        .frame(width: 6, height: 6)
      Text(label)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(EMVColor.secondary)
    }
    .accessibilityElement(children: .combine)
  }

  private var bodyHeader: some View {
    HStack(spacing: 12) {
      Emblem()
      VStack(alignment: .leading, spacing: 2) {
        Text("EMV").font(.system(size: 20, weight: .semibold, design: .rounded))
        Text("语音操作，清楚可控")
          .font(.system(size: 11.5))
          .foregroundStyle(EMVColor.secondary)
      }
      Spacer(minLength: 10)
      status(c.hasASR, c.hasASR ? "语音已配置" : "语音待配置")
      status(c.hasLLM, c.hasLLM ? "模型已配置" : "模型待配置")
      Button(action: toggleSettings) {
        Label(
          c.showSettings ? "返回" : "设置",
          systemImage: c.showSettings ? "arrow.left" : "slider.horizontal.3")
      }
      .buttonStyle(EMVQuietButtonStyle())
      .keyboardShortcut(",", modifiers: .command)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(EMVColor.window)
  }

  var body: some View {
    VStack(spacing: 0) {
      bodyHeader
      Divider().overlay(EMVColor.line)
      ScrollView {
        Group {
          if c.showSettings { settings } else { workspace }
        }
        .padding(20)
        .frame(maxWidth: 900, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .scrollIndicators(.automatic)
      Divider().overlay(EMVColor.line)
      footer
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(EMVColor.window)
    }
    .frame(minWidth: 680, idealWidth: 740, maxWidth: .infinity,
           minHeight: 620, idealHeight: 720, maxHeight: .infinity)
    .background(EMVColor.window)
    .tint(EMVColor.accent)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      c.refresh()
    }
  }

  private var footer: some View {
    HStack(spacing: 15) {
      permission(
        "麦克风", c.micGranted,
        inactive: microphonePending ? "等待授权" : microphoneSettings ? "麦克风设置" : "允许麦克风"
      ) { microphoneButton() }
      .disabled(microphonePending)
      permission("辅助功能", c.trusted, inactive: "辅助功能设置") {
        c.refresh()
        if !c.trusted { openPrivacy("Accessibility") }
      }
      .help("如果列表里没有 EMV，可用加号选择已安装的 EMV.app")
      Spacer(minLength: 8)
      Button("刷新") { c.refresh() }
        .buttonStyle(.plain)
        .foregroundStyle(EMVColor.secondary)
      Button("退出") { NSApp.terminate(nil) }
        .buttonStyle(.plain)
        .foregroundStyle(EMVColor.secondary)
    }
    .font(.system(size: 11.5, weight: .medium))
  }

  @ViewBuilder
  private func permission(
    _ label: String, _ enabled: Bool, inactive: String, _ fn: @escaping () -> Void
  ) -> some View {
    if enabled {
      Label("\(label)已授权", systemImage: "checkmark.circle.fill")
        .foregroundStyle(EMVColor.secondary)
    } else {
      Button(action: fn) {
        Label(inactive, systemImage: "lock")
      }
      .buttonStyle(.plain)
      .foregroundStyle(EMVColor.accent)
    }
  }

  private func toggleSettings() {
    c.stop(silent: true)
    c.showSettings.toggle()
    c.refresh()
    asr = ""
    llm = ""
    c.problem = false
    c.message = c.showSettings ? "密钥仅保存在本机钥匙串" : "按住快捷键说话，或先在练习区试一条指令"
  }

  private func openPrivacy(_ section: String) {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + section)
    {
      NSWorkspace.shared.open(url)
    }
  }

  private var needsSetup: Bool { !c.hasASR || !c.micGranted || !c.trusted }
  private var setupCount: Int { [c.hasASR, c.micGranted, c.trusted].filter { $0 }.count }

  private var workspace: some View {
    VStack(alignment: .leading, spacing: 12) {
      if needsSetup { setupGuide }
      voiceConsole
      driveControl
      practice
      latency
    }
  }

  private var setupGuide: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 12) {
        ZStack {
          Circle().fill(EMVColor.accent.opacity(0.13))
          Text("\(setupCount)/3")
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(EMVColor.accent)
            .monospacedDigit()
        }
        .frame(width: 38, height: 38)
        VStack(alignment: .leading, spacing: 3) {
          Text(setupCount == 2 ? "再完成一项，即可完整使用" : "先把语音准备好")
            .font(.system(size: 13, weight: .semibold))
          Text(setupDetail)
            .font(.system(size: 11.5))
            .foregroundStyle(EMVColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 6)
        Button(setupActionTitle, action: continueSetup)
          .buttonStyle(EMVProminentButtonStyle())
          .disabled(microphonePending && !c.micGranted)
      }
      HStack(spacing: 16) {
        setupStep(c.hasASR, "语音配置")
        setupStep(c.micGranted, "麦克风")
        setupStep(c.trusted, "辅助功能")
        Spacer(minLength: 0)
      }
    }
    .padding(14)
    .background(EMVColor.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .stroke(EMVColor.accent.opacity(0.25), lineWidth: 0.8))
  }

  private func setupStep(_ complete: Bool, _ title: String) -> some View {
    Label(title, systemImage: complete ? "checkmark.circle.fill" : "circle")
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(complete ? EMVColor.accent : EMVColor.secondary)
      .accessibilityLabel("\(title)：\(complete ? "已完成" : "未完成")")
  }

  private var setupDetail: String {
    if !c.hasASR { return "保存语音识别 Key；辅助功能仅在实际控制桌面时需要。" }
    if !c.micGranted { return "语音识别已配置。允许麦克风后，就可以按住快捷键说话。" }
    return "语音已可用。授权辅助功能后才能控制其他应用；不授权也可预览。"
  }

  private var setupActionTitle: String {
    if !c.hasASR { return "配置语音" }
    if !c.micGranted { return microphoneSettings ? "打开麦克风设置" : "允许麦克风" }
    return "打开辅助功能设置"
  }

  private func continueSetup() {
    if !c.hasASR {
      if !c.showSettings { toggleSettings() }
    } else if !c.micGranted {
      microphoneButton()
    } else {
      openPrivacy("Accessibility")
    }
  }

  private var voiceTitle: String {
    if c.awaitingApproval { return "等待你的确认" }
    if c.listening { return c.live ? "连续聆听中" : "正在聆听" }
    if c.working && c.metric.path.hasPrefix("自检") { return "正在验证指针" }
    if c.working {
      if c.isLab { return "正在运行本机练习" }
      return c.canDrive ? "正在执行桌面操作" : "正在生成预览"
    }
    if !c.hasASR { return "从语音配置开始" }
    if !c.micGranted { return "语音已配置，等待麦克风授权" }
    return "准备就绪"
  }

  private var voiceIcon: String {
    if c.awaitingApproval { return "hand.raised.fill" }
    if c.listening { return "waveform" }
    if c.working { return "cursorarrow.rays" }
    return "mic.fill"
  }

  private var voiceConsole: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(alignment: .center, spacing: 12) {
        ZStack {
          Circle().fill(EMVColor.accent.opacity(c.listening ? 0.19 : 0.11))
          Image(systemName: voiceIcon)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(c.problem ? EMVColor.warning : EMVColor.accent)
        }
        .frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 4) {
          Text(voiceTitle)
            .font(.system(size: 17, weight: .semibold))
            .lineLimit(1)
          Text(c.message)
            .font(.system(size: 12))
            .foregroundStyle(c.problem ? EMVColor.warning : EMVColor.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 6)
        Button(action: primaryVoiceAction) {
          Label(
            c.busy ? "停止" : c.hasASR ? "开始聆听" : "配置语音",
            systemImage: c.busy ? "stop.fill" : c.hasASR ? "mic.fill" : "slider.horizontal.3")
            .frame(minWidth: 78)
        }
        .buttonStyle(EMVProminentButtonStyle(
          color: c.busy ? EMVColor.stop : EMVColor.accent,
          foreground: c.busy ? .white : EMVColor.onAccent))
        .disabled(!c.busy && c.hasASR && !c.micGranted)
      }

      if c.listening || !c.transcript.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          if c.listening {
            VoiceWave(listening: true, meter: c.meter, reduceMotion: reduceMotion)
          }
          if !c.transcript.isEmpty {
            Text(transcriptEyebrow)
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(EMVColor.secondary)
            Text(c.transcript)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(EMVColor.ink)
              .lineLimit(3)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(EMVColor.sunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(EMVColor.line.opacity(0.65), lineWidth: 0.6))
      }

      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 7) {
          Text("本机练习指令")
            .font(.system(size: 11, weight: .semibold))
          Text("练习只在 EMV 内执行。模型规划会发送指令和练习控件")
            .font(.system(size: 10.5))
            .foregroundStyle(EMVColor.secondary)
          Spacer(minLength: 0)
        }
        HStack(spacing: 8) {
          HStack(spacing: 8) {
            Image(systemName: "keyboard")
              .foregroundStyle(EMVColor.secondary)
            TextField("例如：点击增加", text: $text)
              .textFieldStyle(.plain)
              .onSubmit { run(false) }
          }
          .fieldSurface()
          Button("运行练习") { run(false) }
            .buttonStyle(EMVQuietButtonStyle())
          Button("模型规划") { run(true) }
            .buttonStyle(EMVQuietButtonStyle())
            .disabled(!c.hasLLM)
            .help(c.hasLLM ? "让 DeepSeek 规划这条指令，会发送指令和练习控件" : "请先在设置中配置 DeepSeek")
        }
      }

      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 12) {
          HStack(spacing: 6) {
            KeyCap(text: "⌃⌥空格")
            Text("按住说话 · 松开提交").shortcutText
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 6) {
            KeyCap(text: "⌃⌥L")
            Text("连续聆听").shortcutText
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 12) {
          HStack(spacing: 6) {
            KeyCap(text: "⌃⌥K")
            Text("前台文字指令").shortcutText
            KeyCap(text: "⌃⌥N")
            Text("显示编号").shortcutText
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 6) {
            KeyCap(text: "⌃⌥Esc")
            Text("全局停止").shortcutText
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if !c.hotkeyOK {
        Label("部分快捷键被占用，请使用菜单栏中的相同命令。", systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 11))
          .foregroundStyle(EMVColor.warning)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .sectionSurface(padding: 14)
  }

  private var transcriptEyebrow: String {
    if c.metric.path.hasPrefix("自检") { return "指针自检 · 独立测试窗口" }
    if c.working || c.awaitingApproval { return "当前指令 · 已提交" }
    if c.listening { return "聆听文本 · 可能随语音更新" }
    return "最近识别结果"
  }

  private func primaryVoiceAction() {
    if c.busy {
      c.stop()
    } else if !c.hasASR {
      if !c.showSettings { toggleSettings() }
    } else {
      c.start(live: true)
    }
  }

  private var driveControl: some View {
    HStack(alignment: .center, spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(EMVColor.raised)
        Image(systemName: c.canDrive ? "cursorarrow.click.2" : "eye")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(c.canDrive ? EMVColor.accent : EMVColor.secondary)
      }
      .frame(width: 34, height: 34)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text("桌面控制").font(.system(size: 13, weight: .semibold))
          Text(c.canDrive ? "允许执行" : "仅预览")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(c.canDrive ? EMVColor.accent : EMVColor.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
              c.canDrive ? EMVColor.accent.opacity(0.11) : EMVColor.raised,
              in: Capsule())
        }
        Text(driveDetail)
          .font(.system(size: 11.5))
          .foregroundStyle(EMVColor.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Toggle("允许桌面控制", isOn: $c.canDrive)
        .labelsHidden()
        .toggleStyle(.switch)
        .disabled(!c.trusted)
        .onChange(of: c.canDrive) { _, _ in c.stop(silent: true) }
    }
    .sectionSurface(padding: 12)
  }

  private var driveDetail: String {
    if !c.trusted {
      return "需要辅助功能权限，桌面只显示指针。下方练习可独立使用。"
    }
    if c.canDrive {
      return "可向当前前台应用发送事件，需审阅的操作先确认。移动鼠标或按 ⌃⌥Esc 停止。本机练习不受影响。"
    }
    return "桌面只预览指针，不发送事件。主界面练习不控制桌面，模型规划仍会发送指令和练习控件。"
  }

  private var practice: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 7) {
            Text("本机练习").font(.system(size: 14, weight: .semibold))
            Text("不控制其他应用")
              .font(.system(size: 10, weight: .medium))
              .foregroundStyle(EMVColor.secondary)
          }
          Text("点击按钮，或说「点击增加」验证本机指令与指针")
            .font(.system(size: 11.5))
            .foregroundStyle(EMVColor.secondary)
        }
        Spacer(minLength: 8)
        HStack(alignment: .lastTextBaseline, spacing: 6) {
          Text("计数")
            .font(.system(size: 10.5))
            .foregroundStyle(EMVColor.secondary)
          Text("\(c.labCount)")
            .font(.system(size: 21, weight: .semibold, design: .rounded))
            .foregroundStyle(EMVColor.accent)
            .monospacedDigit()
            .frame(minWidth: 24, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(EMVColor.sunken, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      HStack(spacing: 8) {
        ForEach(0..<3, id: \.self) { index in
          LabButton(id: index + 1, title: ["增加", "减少", "重置"][index], model: c)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
      }
      if !c.labText.isEmpty {
        Label(c.labText, systemImage: "text.quote")
          .font(.system(size: 12))
          .foregroundStyle(EMVColor.secondary)
          .lineLimit(2)
          .textSelection(.enabled)
      }
      Divider().overlay(EMVColor.line.opacity(0.75))
      HStack(spacing: 8) {
        Button("沙盒任务清单") { c.openTaskList() }
          .disabled(c.busy)
          .help("打开由 EMV 启动的安全练习清单，不是用户任务记录")
        Button("指针自检") { c.demonstrate() }
          .disabled(!c.trusted || c.busy)
          .help("在独立测试窗口点击三个按钮，不用麦克风、不调用模型")
        Button("显示编号") { c.typed("显示编号") }
          .help("仅为本机练习区控件显示编号，不在桌面执行")
        Spacer(minLength: 0)
      }
      .buttonStyle(EMVQuietButtonStyle(compact: true))
    }
    .sectionSurface(padding: 14)
  }

  private var latency: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Button {
          withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            showMetrics.toggle()
          }
        } label: {
          HStack(spacing: 7) {
            Image(systemName: "chevron.right")
              .font(.system(size: 9, weight: .bold))
              .rotationEffect(.degrees(showMetrics ? 90 : 0))
            Text("本次延迟").font(.system(size: 12, weight: .semibold))
            Text(c.metric.path)
              .font(.system(size: 11))
              .foregroundStyle(EMVColor.secondary)
              .lineLimit(1)
            if let total = c.metric.total {
              Text("合计 \(String(format: total < 10 ? "%.2f" : "%.0f", total)) ms")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(EMVColor.ink)
                .monospacedDigit()
                .fixedSize()
            }
          }
        }
        .buttonStyle(.plain)
        Spacer(minLength: 6)
        Button {
          showHistory.toggle()
        } label: {
          Label("分组统计", systemImage: "chart.bar.xaxis")
        }
        .buttonStyle(EMVQuietButtonStyle(compact: true))
        .help("查看真实语音桌面派发的分组统计")
        .accessibilityLabel("语音派发分组统计")
        .popover(isPresented: $showHistory, arrowEdge: .top) { history }
      }
      if showMetrics {
        VStack(alignment: .leading, spacing: 12) {
          Divider().overlay(EMVColor.line.opacity(0.75))
          HStack(spacing: 8) {
            metric(
              c.metric.useAcousticTail ? "估计音尾 → 定稿" : c.metric.fromVAD ? "断句 → 定稿" : "松键 → 定稿",
              c.metric.asr)
            metric("推理等待", c.metric.plan)
            metric("定稿 → 首绘", c.metric.draw)
            metric("定稿 → 派发", c.metric.dispatched)
            metric("合计至派发", c.metric.total)
          }
          if let full = c.metric.fullPlan {
            Text("模型全程 \(String(format: "%.0f", full)) ms")
              .font(.system(size: 11))
              .foregroundStyle(EMVColor.secondary)
          }
        }
        .padding(.top, 11)
      }
    }
    .sectionSurface(padding: 12)
  }

  private func metric(_ title: String, _ value: Double?) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title)
        .font(.system(size: 10))
        .foregroundStyle(EMVColor.secondary)
        .lineLimit(1)
      HStack(alignment: .lastTextBaseline, spacing: 3) {
        Text(value.map { String(format: $0 < 10 ? "%.2f" : "%.0f", $0) } ?? "—")
          .font(.system(size: 17, weight: .medium, design: .rounded))
          .monospacedDigit()
        Text("ms").font(.system(size: 9)).foregroundStyle(EMVColor.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var history: some View {
    let rows = c.dispatchHistory.summaries()
    return VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("说完到首个系统动作").font(.headline)
        Spacer()
        Button("清除统计") { c.dispatchHistory = DispatchHistory() }.disabled(rows.isEmpty)
      }
      if rows.isEmpty {
        Text("还没有语音派发记录。按住 ⌃⌥空格说一句话，松开后成功发出桌面动作即可计时。")
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Grid(alignment: .trailing, horizontalSpacing: 15, verticalSpacing: 10) {
          GridRow {
            Text("毫秒").gridColumnAlignment(.leading)
            Text("定稿")
            Text("等模型")
            Text("P50")
            Text("P95")
            Text("<500 / 次数")
          }
          .foregroundStyle(.secondary)
          ForEach(rows, id: \.group) { row in
            GridRow {
              Text(row.group.rawValue)
              Text(String(format: "%.0f", row.speech))
              Text(row.wait.map { String(format: "%.1f", $0) } ?? "—")
              Text(String(format: "%.0f", row.median)).bold()
              Text(String(format: "%.0f", row.p95))
              Text("\(row.under500) / \(row.count)")
            }
          }
        }
        .monospacedDigit()
      }
      Text("从本机估计音尾计时。定稿和等待模型各列为中位数。只统计实际发出的首个动作，未核验任务是否正确。预览、面板练习和未执行的指令不计。")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Text("仅在内存保留最近 100 次耗时和分组，退出清空。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(18)
    .frame(width: 510, alignment: .leading)
  }

  private func run(_ remote: Bool) {
    let line = text.isEmpty ? "点击增加" : text
    text = ""
    c.typed(line, forcePlanner: remote)
  }

  private var settings: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 5) {
          Text("模型与隐私").font(.system(size: 20, weight: .semibold))
          Text("已配置只表示凭据已保存在本机，不代表服务已连接。语音识别会发送音频。桌面推理由共享开关启用，会发送指令、应用名和可见控件名称。主界面模型规划不受此开关限制，会发送指令和练习控件。")
            .font(.system(size: 12))
            .foregroundStyle(EMVColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 6)
        Button("保存配置", action: saveConfiguration)
          .buttonStyle(EMVProminentButtonStyle())
      }

      VStack(alignment: .leading, spacing: 0) {
        settingsHeader(
          "豆包流式语音识别 2.0", icon: "waveform", configured: c.hasASR)
          .padding(.bottom, 13)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "语音 API Key",
          detail: "仅保存在本机钥匙串；留空则沿用已保存的值。输入始终隐藏。") {
            SecureField("豆包语音 API Key", text: $asr)
              .textFieldStyle(.plain)
              .fieldSurface()
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "连续语音断句",
          detail: "语音端判断一句话结束的静默参数，不是安全改口时间。按住 ⌃⌥空格时松开即提交。") {
            Picker("连续语音断句", selection: $c.silence) {
              ForEach(SpeechWire.silenceChoices, id: \.self) { value in
                Text("\(value) ms").tag(value)
              }
            }
            .labelsHidden()
            .frame(width: 118)
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "连续动作改口保护",
          detail: "仅在连续模式发动作前检查是否续说；按住说话模式不经过这段等待。") {
            Text("\(Int(CorrectionFence.graceMS)) ms")
              .font(.system(size: 12, weight: .semibold, design: .rounded))
              .monospacedDigit()
              .foregroundStyle(EMVColor.secondary)
              .padding(.horizontal, 10)
              .padding(.vertical, 7)
              .background(EMVColor.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          }
          .padding(.vertical, 12)
      }
      .sectionSurface()

      VStack(alignment: .leading, spacing: 0) {
        settingsHeader("DeepSeek 推理", icon: "sparkles", configured: c.hasLLM)
          .padding(.bottom, 13)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "服务地址",
          detail: "HTTPS Base URL（含版本路径）。更换地址后需重新填写对应 Key。") {
            TextField("https://example.com/v1", text: $c.base)
              .textFieldStyle(.plain)
              .fieldSurface()
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow("模型 ID", detail: "发送推理请求时使用的模型标识。") {
          TextField("模型 ID", text: $c.model)
            .textFieldStyle(.plain)
            .fieldSurface()
        }
        .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "推理 API Key",
          detail: "严格隐藏输入；留空则沿用当前服务地址已保存的值。") {
            SecureField("推理 API Key", text: $llm)
              .textFieldStyle(.plain)
              .fieldSurface()
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "共享推理上下文",
          detail: "开启后，桌面推理会发送指令、前台应用名和可见控件名称。关闭后，桌面操作只使用本机规则。主界面模型规划不受此开关限制。") {
            Toggle("共享推理上下文", isOn: $c.shareLabels)
              .labelsHidden()
              .toggleStyle(.switch)
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "边听边规划",
          detail: "会发送临时稿和预测句，每句最多两次，终稿一致后才沿用。桌面使用需开启共享，本机练习无需开启，但同样会发送。") {
            Toggle("边听边规划", isOn: $c.spec)
              .labelsHidden()
              .toggleStyle(.switch)
          }
          .padding(.vertical, 12)
        Divider().overlay(EMVColor.line.opacity(0.75))
        settingRow(
          "允许少量导航点击",
          detail: "仅本次运行、仅符合本机导航规则的控件；需先开启共享，关闭共享会自动关闭。") {
            Toggle("允许少量导航点击", isOn: $c.quickNavigation)
              .labelsHidden()
              .toggleStyle(.switch)
              .disabled(!c.shareLabels)
          }
          .padding(.vertical, 12)
        Label(
          "其他需审阅点击和模型输入仍会先确认。成功用语仅在内存保留 5 分钟，退出不留下任务记录。",
          systemImage: "lock.shield")
          .font(.system(size: 11))
          .foregroundStyle(EMVColor.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 12)
      }
      .sectionSurface()

      HStack(alignment: .top, spacing: 10) {
        Image(systemName: c.problem ? "exclamationmark.circle.fill" : "info.circle.fill")
          .foregroundStyle(c.problem ? EMVColor.warning : EMVColor.accent)
        VStack(alignment: .leading, spacing: 4) {
          Text(c.message)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(c.problem ? EMVColor.warning : EMVColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Text("保存仅校验并保存配置，不测试连接；密钥留空则沿用已保存的值。")
            .font(.system(size: 10.5))
            .foregroundStyle(EMVColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 4)
    }
  }

  private func saveConfiguration() {
    c.save(asr, llm)
    if !c.problem {
      asr = ""
      llm = ""
    }
  }

  private func settingsHeader(_ title: String, icon: String, configured: Bool) -> some View {
    HStack(spacing: 10) {
      Label(title, systemImage: icon)
        .font(.system(size: 14, weight: .semibold))
      Spacer(minLength: 8)
      status(configured, configured ? "Key 已保存" : "尚未配置")
    }
  }

  private func settingRow<Content: View>(
    _ title: String, detail: String, @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .center, spacing: 18) {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 12.5, weight: .medium))
        Text(detail)
          .font(.system(size: 11))
          .foregroundStyle(EMVColor.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      content()
        .frame(minWidth: 220, maxWidth: 300, alignment: .trailing)
    }
  }
}

private extension Text {
  var shortcutText: some View {
    self.font(.system(size: 11)).foregroundStyle(EMVColor.secondary)
  }
}

/// The controller owns approval, timeout and cancellation. This view only
/// presents that real transaction and reports the user's choice back to it.
struct ApprovalView: View {
  let text: String
  let resolve: (Bool) -> Void
  @State private var started = Date()

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 12) {
        ZStack {
          Circle().fill(EMVColor.warning.opacity(0.13))
          Image(systemName: "hand.raised.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(EMVColor.warning)
        }
        .frame(width: 40, height: 40)
        VStack(alignment: .leading, spacing: 5) {
          Text("确认这次操作").font(.system(size: 16, weight: .semibold))
          ScrollView(.vertical) {
            Text(text)
              .font(.system(size: 13))
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 48)
          .scrollIndicators(.automatic)
        }
      }
      Text(text.count > 52
           ? "确认前不会执行。长文可滚动，Enter 不会放行，Esc 仅取消。"
           : "确认前不会执行。Enter 不会放行，Esc 仅取消。")
        .font(.system(size: 11))
        .foregroundStyle(EMVColor.secondary)
        .lineLimit(1)
      Spacer(minLength: 0)
      HStack(spacing: 9) {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let remaining = max(0, 15 - Int(context.date.timeIntervalSince(started)))
          Text("\(remaining) 秒后自动取消")
            .font(.system(size: 11))
            .foregroundStyle(EMVColor.secondary)
            .monospacedDigit()
        }
        Spacer(minLength: 6)
        Button("取消") { resolve(false) }
          .buttonStyle(EMVQuietButtonStyle())
          .keyboardShortcut(.cancelAction)
        Button("确认操作") { resolve(true) }
          .buttonStyle(EMVProminentButtonStyle())
      }
    }
    .padding(20)
    .frame(width: 460, height: 190)
    .background(EMVColor.window)
    .tint(EMVColor.accent)
  }
}
