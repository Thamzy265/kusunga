import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_lifecycle.dart';
import 'quit_guard.dart';

/// Every way out of the app ends with the history closed cleanly:
///  - tray Quit: [quitFromTray];
///  - Cmd+Q, Dock Quit, log out, shut down: native asks Dart to flush
///    ([listenForNativeFlush]) and waits for the answer.
///
/// Before anything is stopped or closed, both ask first if an edit is unsaved
/// (M1.14, `docs/design/ask-before-quit.md`): that quit ends there, and a new
/// one starts if the user chooses to go on. [quitNow] never asks.
class QuitFlow {
  QuitFlow({
    required this.lifecycle,
    required this.closeHistory,
    required this.stopTray,
    required this.stopWindow,
    required this.guard,
    required this.showWindow,
  });

  final AppLifecycle lifecycle;
  final Future<void> Function() closeHistory;
  final Future<void> Function() stopTray;
  final Future<void> Function() stopWindow;

  /// Knows the open editor, if any.
  final QuitGuard guard;

  /// Puts the picker or the toast away and shows the window, for the
  /// question. False (and logged there) if that failed.
  final Future<bool> Function() showWindow;
  Future<void>? _closing;
  Future<void>? _quitting;
  var _asking = false;

  /// Closes the history once, whichever exit path gets here first. A failure
  /// never stops the quit.
  Future<void> flush() => _closing ??= _flush();

  Future<void> _flush() async {
    try {
      await closeHistory();
    } catch (_) {
      // The history store logs its own failure; quitting must go on.
    }
  }

  void listenForNativeFlush() => lifecycle.onFlush(
    flush,
    mayQuit: _mayQuit,
    onQuitStopped: () => unawaited(
      _askThenQuit().catchError((Object error) {
        debugPrint('Kusunga: quit failed (${error.runtimeType})');
      }),
    ),
  );

  /// False if a quit now would lose an unsaved edit. Once a quit has started,
  /// or the history is closed, nothing can be saved any more, so it goes on.
  /// So does a check that fails: the user must always be able to quit.
  bool _mayQuit() {
    if (_quitting != null || _closing != null) return true;
    try {
      return !guard.hasUnsavedChanges;
    } catch (error) {
      debugPrint('Kusunga: unsaved check failed (${error.runtimeType})');
      return true;
    }
  }

  /// The tray Quit item.
  Future<void> quitFromTray() => _mayQuit() ? quitNow() : _askThenQuit();

  /// Shows the window and asks. One question at a time: a quit while it is
  /// open only brings the window forward.
  Future<void> _askThenQuit() async {
    if (_mayQuit()) return quitNow(); // Saved in the meantime.
    if (_asking) {
      await showWindow();
      return;
    }
    _asking = true;
    var quit = false;
    try {
      // With no window there is nobody to ask: the next quit tries again.
      if (await showWindow()) quit = await guard.ask();
    } catch (error) {
      debugPrint('Kusunga: quit question failed (${error.runtimeType})');
    } finally {
      _asking = false;
    }
    if (quit) await quitNow();
  }

  /// Quits without asking: the user has answered, or Delete everything has
  /// already removed the data.
  Future<void> quitNow() => _quitting ??= _quit();

  Future<void> _quit() async {
    // A tray or window that fails to stop must not keep the history open or
    // stop the app from quitting.
    try {
      await stopTray();
    } catch (_) {}
    try {
      await stopWindow();
    } catch (_) {}
    await flush();
    try {
      await lifecycle.quit();
    } catch (_) {
      // Native could not quit: forget this attempt so choosing Quit again
      // tries again.
      _quitting = null;
      rethrow;
    }
  }
}
