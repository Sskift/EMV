import AppKit
import Carbon.HIToolbox

@MainActor final class Shortcuts {
  private var refs: [EventHotKeyRef] = []
  private var handler: EventHandlerRef?
  private var monitors: [Any] = []
  private var anchor: CGPoint?
  private weak var c: Control?
  init(_ control: Control) {
    c = control
    var specs = [
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    let rc = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, opaque in
        guard let event, let opaque else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x454D_5659
        else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        let id = key.id
        let holder = Unmanaged<Shortcuts>.fromOpaque(opaque).takeUnretainedValue()
        MainActor.assumeIsolated { holder.fire(id, down: down) }
        return noErr
      }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    if rc != noErr { control.hotkeyOK = false }
    for (index, code) in [kVK_Space, kVK_ANSI_L, kVK_ANSI_N, kVK_Escape, kVK_ANSI_K].enumerated() {
      var ref: EventHotKeyRef?
      let k = EventHotKeyID(signature: 0x454D_5659, id: UInt32(index + 1))
      let err = RegisterEventHotKey(
        UInt32(code), UInt32(controlKey | optionKey), k, GetApplicationEventTarget(), 0, &ref)
      if err == noErr, let ref { refs.append(ref) } else { control.hotkeyOK = false }
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: .keyDown,
      handler: { [weak control] e in
        if e.keyCode == kVK_Escape, control?.busy == true {
          control?.stop()
          return nil
        }
        return e
      })
    {
      monitors.append(local)
    }
    // Command hotkeys use Carbon. A global key listener is optional. Never
    // request Input Monitoring on launch just to support bare Escape.
    var events: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel,
    ]
    if CGPreflightListenEventAccess() { events.insert(.keyDown) }
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: events,
      handler: { [weak self] e in
        guard let self, let control = self.c, control.busy,
          e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Desktop.tag
        else { return }
        if e.type == .keyDown && e.keyCode == kVK_Escape {
          control.stop()
          return
        }
        if control.awaitingApproval && e.type == .mouseMoved {
          self.anchor = NSEvent.mouseLocation
          return
        }
        if e.type == .mouseMoved {
          let point = NSEvent.mouseLocation
          let old = self.anchor ?? point
          self.anchor = old
          if point.distance(to: old) < 14 { return }
        }
        control.takeover()
      })
    {
      monitors.append(global)
    }
  }
  func fire(_ code: UInt32, down: Bool) {
    guard let c else { return }
    if down { anchor = NSEvent.mouseLocation }
    switch (code, down) {
    case (1, true): c.start(live: false)
    case (1, false): c.release()
    case (2, true): if c.live { c.stop() } else { c.start(live: true) }
    case (3, true): c.numbers()
    case (4, true):
      c.stop()
      c.commandBar.orderOut(nil)
    case (5, true): c.commandBar.present()
    default: break
    }
  }
  deinit {
    for ref in refs { UnregisterEventHotKey(ref) }
    if let handler { RemoveEventHandler(handler) }
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
  }
}
