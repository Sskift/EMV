import AVFoundation
import AppKit
import SwiftUI
import VoiceCore

private let accent = Color(red: 0.40, green: 0.94, blue: 0.79)
private let faint = Color.white.opacity(0.64)
private let panelColor = Color.white.opacity(0.055)
private let edge = Color.white.opacity(0.10)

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
    let b = NSButton(
      title: title, target: context.coordinator, action: #selector(Coordinator.tapped))
    b.bezelStyle = .rounded
    b.controlSize = .large
    b.setContentHuggingPriority(.defaultLow, for: .horizontal)
    b.setAccessibilityLabel(title)
    model.labButtons[id] = b
    return b
  }
  func updateNSView(_ view: NSButton, context: Context) {
    view.bezelColor = model.labButton == title ? .systemTeal : nil
  }
}
private struct Panel: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(18).background(panelColor, in: RoundedRectangle(cornerRadius: 17))
      .overlay(RoundedRectangle(cornerRadius: 17).stroke(edge, lineWidth: 1))
  }
}
private struct Emblem: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 13).fill(accent)
      Image(systemName: "waveform").font(.system(size: 23, weight: .bold)).foregroundStyle(.black)
    }.frame(width: 44, height: 44)
  }
}
struct Dashboard: View {
  @ObservedObject var c: Control
  @State private var text = ""
  @State private var asr = ""
  @State private var llm = ""
  @State private var microphonePending = false
  @State private var microphoneAsked = false
  @State private var showHistory = false
  private var microphoneSettings: Bool {
    microphoneAsked || AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined
  }
  /// Only the visible permission button may trigger the macOS sheet. Never
  /// follow a denial with a second prompt or a jump into System Settings.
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
      Circle().fill(ok ? accent : Color.gray).frame(width: 6, height: 6)
      Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(ok ? Color.white : faint)
    }
  }
  private func metric(_ title: String, _ value: Double?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 11)).foregroundStyle(faint)
      HStack(alignment: .lastTextBaseline, spacing: 4) {
        Text(value.map { String(format: $0 < 10 ? "%.2f" : "%.0f", $0) } ?? "—")
          .font(.system(size: 19, weight: .medium, design: .rounded)).monospacedDigit()
        Text("ms").font(.caption2).foregroundStyle(faint)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func permission(
    _ label: String, _ enabled: Bool, inactive: String, _ fn: @escaping () -> Void
  ) -> some View {
    Button(action: fn) {
      Label(
        enabled ? "\(label)已授权" : inactive, systemImage: enabled ? "checkmark.circle" : "lock"
      ).font(.system(size: 12))
    }
    .disabled(enabled)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 13) {
        Emblem()
        VStack(alignment: .leading, spacing: 2) {
          Text("EMV").font(.system(size: 23, weight: .bold, design: .rounded))
          Text("Everything My Voice").font(.system(size: 11, weight: .medium)).foregroundStyle(
            faint)
        }
        Spacer()
        status(c.hasASR, "豆包")
        status(c.hasLLM, "DeepSeek")
        Button {
          c.stop(silent: true)
          c.showSettings.toggle()
          c.refresh()
          asr = ""
          llm = ""
          c.problem = false
          c.message = c.showSettings ? "密钥仅在本机钥匙串保存" : "在练习区试一条指令"
        } label: {
          Label(
            c.showSettings ? "回到练习区" : "模型设置",
            systemImage: c.showSettings ? "arrow.left" : "slider.horizontal.3")
        }.controlSize(.large)
      }
      if c.showSettings { settings } else { workspace }
      Spacer(minLength: 0)
      HStack {
        permission(
          "麦克风", c.micGranted,
          inactive: microphonePending ? "等待授权" : microphoneSettings ? "麦克风设置" : "允许麦克风"
        ) { microphoneButton() }.disabled(microphonePending)
        permission("辅助功能", c.trusted, inactive: "辅助功能设置") {
          c.refresh()
          if !c.trusted { openPrivacy("Accessibility") }
        }.help("如果列表里没有 EMV，可用加号选择已安装的 EMV.app")
        Spacer()
        Button("刷新权限") { c.refresh() }.buttonStyle(.plain).foregroundStyle(faint)
        Button("退出 EMV") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(faint)
      }.font(.system(size: 12))
    }.padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 20).frame(width: 628, height: 630)
      .background(
        LinearGradient(
          colors: [
            Color(red: 0.06, green: 0.125, blue: 0.14), Color(red: 0.060, green: 0.077, blue: 0.10),
          ], startPoint: .topLeading, endPoint: .bottomTrailing
        ).ignoresSafeArea()
      )
      .preferredColorScheme(.dark).tint(accent)
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in c.refresh() }
  }
  private func openPrivacy(_ section: String) {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + section)
    {
      NSWorkspace.shared.open(url)
    }
  }
  private var workspace: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          Label(
            c.listening ? "正在听" : "按住  ⌃ ⌥ 空格  说话",
            systemImage: c.listening ? "waveform" : "mic.fill"
          )
          .font(.system(size: 17, weight: .semibold)).foregroundStyle(accent)
          Spacer()
          Text(c.hotkeyOK ? "⌃⌥L  连续    ⌃⌥K  文字    Esc  停止" : "快捷键被占用，请使用菜单栏")
            .font(.system(size: 12)).foregroundStyle(faint)
        }
        HStack(spacing: 3) {
          ForEach(0..<68, id: \.self) { n in
            let h = abs(sin(Double(n) * 0.39) * cos(Double(n) * 0.11))
            Capsule().fill(accent.opacity(c.listening ? 0.92 : 0.38))
              .frame(maxWidth: .infinity).frame(
                height: 4 + h * (c.listening ? 8 + Double(c.meter) * 26 : 12))
          }
        }.frame(height: 36)
        HStack {
          Text(c.message).foregroundStyle(c.problem ? Color.orange : Color.white).lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          Button(c.busy ? "停止" : "开始聆听") {
            if c.busy {
              c.stop()
            } else if !c.hasASR {
              c.showSettings = true
              c.message = "请先保存豆包 Key"
            } else {
              c.start(live: true)
            }
          }.controlSize(.large)
        }
      }.modifier(Panel())
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("桌面控制").font(.headline)
          Text(c.canDrive ? "对前台应用执行，移动鼠标可中断" : "仅预览指针，练习区按钮仍可操作").foregroundStyle(faint).font(
            .caption)
        }
        Spacer()
        Text(c.canDrive ? "已启用" : "仅预览").foregroundStyle(c.canDrive ? accent : faint)
        Toggle("桌面控制", isOn: $c.canDrive).labelsHidden().toggleStyle(.switch).disabled(!c.trusted)
          .onChange(of: c.canDrive) { _, _ in c.stop(silent: true) }
      }.padding(.horizontal, 5)
      VStack(alignment: .leading, spacing: 11) {
        HStack {
          Text("练习区").font(.headline)
          Text(c.labText.isEmpty ? "试试「点击增加」或「指向重置」" : c.labText).lineLimit(1).foregroundStyle(
            faint
          ).font(.system(size: 12))
          Spacer()
          Text("\(c.labCount)").font(.system(size: 24, weight: .semibold, design: .rounded))
            .foregroundStyle(accent).monospacedDigit()
        }
        HStack(spacing: 8) {
          ForEach(0..<3, id: \.self) { i in
            LabButton(id: i + 1, title: ["增加", "减少", "重置"][i], model: c).frame(maxWidth: .infinity)
          }
        }
        HStack {
          TextField("输入练习指令，回车执行", text: $text).textFieldStyle(.roundedBorder).controlSize(.large)
            .onSubmit { run(false) }
          Button("执行") { run(false) }.controlSize(.large)
          Button("用模型") { run(true) }.controlSize(.large).disabled(!c.hasLLM)
        }
        HStack {
          Image(systemName: "quote.opening")
          Text(c.transcript.isEmpty ? "语音和文字指令会显示在这里" : c.transcript).lineLimit(1)
          Spacer()
          Button("任务清单") { c.openTaskList() }.buttonStyle(.plain).foregroundStyle(accent)
            .disabled(c.busy).help("仅 EMV 启动的任务清单按钮在桌面控制开启后可直接执行")
          Button("指针自检") { c.demonstrate() }.buttonStyle(.plain).foregroundStyle(accent)
            .disabled(!c.trusted || c.busy)
            .help("在独立测试窗口点击三个按钮，不用麦克风、不调用模型")
          Button("显示编号") { c.typed("显示编号") }.buttonStyle(.plain).foregroundStyle(accent)
        }.font(.system(size: 12)).foregroundStyle(faint)
      }.modifier(Panel())
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("本次延迟").font(.headline)
          Button {
            showHistory.toggle()
          } label: {
            Image(systemName: "chart.bar.xaxis")
          }.buttonStyle(.plain).foregroundStyle(accent).help("查看本次运行的语音派发统计")
            .accessibilityLabel("语音派发统计")
            .popover(isPresented: $showHistory, arrowEdge: .top) { history }
          Spacer()
          if let full = c.metric.fullPlan {
            Text("模型全程 " + String(format: "%.0f ms", full)).font(.caption).foregroundStyle(faint)
          }
          Text(c.metric.path).font(.caption).foregroundStyle(accent)
        }
        HStack(spacing: 8) {
          metric(
            c.metric.useAcousticTail ? "估计音尾 → 定稿" : c.metric.fromVAD ? "断句 → 定稿" : "松键 → 定稿",
            c.metric.asr)
          metric("推理等待", c.metric.plan)
          metric("定稿 → 首绘", c.metric.draw)
          metric("定稿 → 派发", c.metric.dispatched)
          metric("合计至派发", c.metric.total)
        }
      }.padding(.horizontal, 5)
    }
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
          }.foregroundStyle(.secondary)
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
        }.monospacedDigit()
      }
      Text("从本机估计音尾计时。定稿和等待模型各列为中位数。只统计实际发出的首个动作，未核验任务是否正确。预览、面板练习和未执行的指令不计。")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text("仅在内存保留最近 100 次耗时和分组，退出清空。")
        .font(.caption).foregroundStyle(.secondary)
    }.padding(18).frame(width: 495, alignment: .leading)
  }
  private func run(_ remote: Bool) {
    let line = text.isEmpty ? "点击增加" : text
    text = ""
    c.typed(line, forcePlanner: remote)
  }
  private var settings: some View {
    VStack(alignment: .leading, spacing: 13) {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text("豆包流式语音识别 2.0").font(.headline)
          Spacer()
          status(c.hasASR, c.hasASR ? "Key 已保存" : "等待配置")
        }
        SecureField("豆包语音 API Key", text: $asr).textFieldStyle(.roundedBorder).controlSize(.large)
        HStack {
          Text("连续操作保留 680 ms 改口时间。按键无此等待").font(.caption).foregroundStyle(faint)
          Spacer()
          Picker("断句", selection: $c.silence) {
            ForEach(SpeechWire.silenceChoices, id: \.self) { value in
              Text("\(value) ms").tag(value)
            }
          }.frame(width: 145)
        }
      }.modifier(Panel())
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("DeepSeek 推理").font(.headline)
          Spacer()
          status(c.hasLLM, c.hasLLM ? "Key 已保存" : "等待配置")
        }
        TextField("HTTPS Base URL（含版本路径）", text: $c.base)
        TextField("模型 ID", text: $c.model)
        SecureField("推理 API Key", text: $llm)
        Toggle("允许把指令、应用名及可见控件名称发给推理服务", isOn: $c.shareLabels)
        Toggle("边听边推理 · 终稿一致再执行，每句最多提前请求两次", isOn: $c.spec)
        Toggle("本次运行允许模型直接点击少数导航项，如今天、已加星标", isOn: $c.quickNavigation).disabled(!c.shareLabels)
        Text("提前推理会发送临时稿和预测句。成功用语只在内存保留 5 分钟。关闭共享后桌面仅用本机规则。").font(.system(size: 11))
          .foregroundStyle(faint)
      }.textFieldStyle(.roundedBorder).controlSize(.large).modifier(Panel())
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(c.message).foregroundStyle(c.problem ? Color.orange : accent).lineLimit(1)
          Text("密钥留空沿用已保存的值。更换服务地址后需重新填写。").foregroundStyle(faint).font(.caption)
        }
        Spacer()
        Button("保存配置") {
          c.save(asr, llm)
          if !c.problem {
            asr = ""
            llm = ""
          }
        }.controlSize(.large)
      }.padding(.horizontal, 4)
    }
  }
}
