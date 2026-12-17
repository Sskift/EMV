#if PAIR_RECEIPTS
  import AppKit
  import Darwin

  /// Only this pair's delegates can contribute rows. A will-close callback
  /// is not proof of a successful AX readback or an observed process exit.
  @MainActor final class PairJournal: NSObject, NSWindowDelegate {
    private let output: FileHandle
    private let finish: @MainActor () -> Void
    private let origin = DispatchTime.now().uptimeNanoseconds
    private var labels: [ObjectIdentifier: String] = [:]
    private var closed = 0

    init?(finish: @escaping @MainActor () -> Void) {
      // mkdir fails closed on any preexisting object, including a symlink.
      guard mkdir(pairJournalPath, 0o700) == 0 else { return nil }
      let directory = open(pairJournalPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard directory >= 0 else { return nil }
      defer { Darwin.close(directory) }
      let fd = openat(
        directory, "events.csv", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { return nil }
      output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      self.finish = finish
      super.init()
      record("start")
    }

    func watch(_ window: NSWindow, index: Int) {
      labels[ObjectIdentifier(window)] = ["sun", "archive"][index]
      window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
      guard let window = notification.object as? NSWindow,
        let label = labels.removeValue(forKey: ObjectIdentifier(window))
      else { return }
      closed += 1
      record(label)
      guard closed == 2 else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
        record("grace_end")
        finish()
      }
    }

    // Headerless CSV: fixed event tag, distinct closing windows, elapsed microseconds.
    private func record(_ event: String) {
      let us = (DispatchTime.now().uptimeNanoseconds - origin) / 1000
      do {
        try output.write(contentsOf: Data("\(event),\(closed),\(us)\n".utf8))
      } catch {
        exit(EXIT_FAILURE)
      }
    }
  }
#endif
