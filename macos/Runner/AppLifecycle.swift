import Cocoa

/// Lets Dart flush and close the database before the app quits, on every exit
/// path (Cmd+Q, Dock Quit, tray Quit, log out, shut down).
///
/// Dart is first asked if it may quit (M1.14): an unsaved edit cancels this
/// quit, and Dart then asks the user. Each quit is answered once. After a
/// cancelled quit the next one starts from the beginning, and late answers or
/// the timeout of an earlier quit do nothing.
final class TerminationCoordinator {
  private enum Phase { case idle, asking, flushing, quitting }

  private let mayQuit: ((@escaping (Bool) -> Void) -> Void)?
  private let flush: ((@escaping () -> Void) -> Void)?
  private let reply: () -> Void
  private let cancel: () -> Void
  private let timeout: TimeInterval
  private var phase = Phase.idle
  /// Counts the quits, so that a callback of an earlier one is recognised.
  private var quit = 0

  /// [mayQuit] asks Dart if nothing is unsaved; nil means there is nothing to
  /// ask. [flush] asks Dart to flush and calls its argument when Dart is done;
  /// nil means there is no Dart side to wait for. [reply] tells AppKit it may
  /// quit, [cancel] that it may not. [timeout] covers the question and the
  /// flush together.
  init(
    mayQuit: ((@escaping (Bool) -> Void) -> Void)? = nil,
    flush: ((@escaping () -> Void) -> Void)?, reply: @escaping () -> Void,
    cancel: @escaping () -> Void = {}, timeout: TimeInterval
  ) {
    self.mayQuit = mayQuit
    self.flush = flush
    self.reply = reply
    self.cancel = cancel
    self.timeout = timeout
  }

  /// Dart's answer to `mayQuit`: only a clear "no" stops a quit. No answer,
  /// an error or an unknown method lets it go on.
  static func clear(_ answer: Any?) -> Bool { (answer as? Bool) ?? true }

  /// Starts a quit that Dart asked for, after the call that asked for it has
  /// returned. [terminate] waits inside itself until the quit is answered, and
  /// a block on the main queue would hold that queue, and with it the timeout,
  /// for as long. So it starts from the run loop instead, in the same modes as
  /// the main queue.
  static func startQuit(_ terminate: @escaping () -> Void) {
    RunLoop.main.perform(inModes: [.common], block: terminate)
  }

  /// The answer to `applicationShouldTerminate`. Called again while a quit is
  /// open, it joins that quit: no second question and no second flush. AppKit
  /// does not always call it: a second direct `terminate:`, while a quit waits
  /// or from inside [cancel], ends the process without asking the delegate.
  func begin() -> NSApplication.TerminateReply {
    guard flush != nil else { return .terminateNow }
    if phase != .idle { return .terminateLater }
    quit += 1
    let id = quit
    phase = .asking
    // Never hang the quit if Dart does not answer.
    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(id) }
    if let mayQuit = mayQuit {
      mayQuit { [weak self] clear in self?.answered(clear, id) }
    } else {
      answered(true, id)
    }
    return .terminateLater
  }

  private func answered(_ clear: Bool, _ id: Int) {
    guard id == quit, phase == .asking else { return }
    if clear {
      phase = .flushing
      flush?({ [weak self] in self?.finish(id) })
    } else {
      phase = .idle
      cancel()
    }
  }

  private func finish(_ id: Int) {
    guard id == quit, phase == .asking || phase == .flushing else { return }
    phase = .quitting
    reply()
  }
}
