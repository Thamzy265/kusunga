import 'dart:io';

/// Everything Kusunga may write to its log. The log takes a code from this
/// list and an optional number, never text, so clipboard content, hashes and
/// app names cannot end up in it.
enum LogCode {
  keychainReadFailed,
  keychainWriteFailed,
  keychainMismatch,
  keychainTimeout,
  encryptionUnavailable,
  dataFolderUnavailable,
  storeUnreadable,
  storeIncompatible,
  storeOpenFailed,
  writeFailed,
  readFailed,
  clipboardLocked,
  clipboardTooLarge,
  clipboardChannelError,
  accessCheckFailed,
  flushFailed,
  // M1.3 picker (design note, "Observability"): codes only, never content,
  // app names or window titles.
  hotkeyRegisterFailed,
  pasteFocusTimeout,
  pastePermissionMissing,
  // Copy-only for another reason: paste mode, a key still held (on Windows
  // also one pressed again right before Ctrl+V), an unreadable integrity
  // level, or no key that types "v"; on Windows also a clipboard another
  // window kept open, or a Ctrl+V Windows did not take in full.
  pasteCopyOnly,
  // Permission state (detail: 1 post, 2 accessibility trusted, 4 listen) at
  // start-up and before each paste, and a debug-build forced post.
  permissionSnapshot,
  pasteForcedPost,
  pasteTargetElevated,
  pasteTargetGone,
  // M1.4 snippets (design note, "Observability"): codes only, never a name,
  // content or type.
  snippetSaveFailed,
  snippetDeleteFailed,
  snippetMoveFailed,
  snippetCapReached,
  // Memory-only or incompatible database: snippets can't be saved.
  snippetsUnavailable,
  // Every paste from the picker: detail 0 history, 1 snippet.
  pasteSource,
  // The copy kept before a migration could not be written: the file is left
  // as it is and this session is memory only (TB-1).
  migrationBackupFailed,
  // The whole text of a snippet could not be read for Edit (TB-2).
  snippetOpenFailed,
  // Debug builds only: a test data profile is in use (never its name or
  // path), it was refused (memory only; detail none = a bad name, 2 = a
  // link in its folder, 3 = a misspelled switch), or there was no key for
  // it to reuse (memory only; a profile never writes a key).
  dataProfileActive,
  dataProfileRejected,
  dataProfileNoKey,
  // M1.5 typed shortcuts (design note, "Observability"): codes only, never a
  // typed key, a shortcut, snippet text or an app name. shortcutTableSize
  // carries the number of shortcuts; shortcutHookFailed a Windows error
  // number.
  shortcutFired,
  shortcutCancelled,
  shortcutSkippedIgnoredApp,
  shortcutSkippedPassword,
  shortcutSkippedUnknownField,
  shortcutSkippedInjected,
  shortcutSkippedAdmin,
  shortcutTapReenabled,
  shortcutTapFailed,
  shortcutHookFailed,
  shortcutPermissionMissing,
  shortcutTableSize,

  // Debug builds only (Mac): QA's switch that lets software-sent keys fire
  // typed shortcuts is on (PM decision 2026-11-09). Logged by native code.
  shortcutSyntheticKeysAllowed,

  // M1.6 sensitive-content protection (design note, "Observability"): codes
  // only, never an app name or text. A copy from an ignored app was skipped
  // before it was read; history was paused (detail: 15 or 60 minutes, or -1
  // until resumed) or resumed (detail: 0 the user, 1 the timer); on Windows
  // the source app of a copy could not be found, so it was captured as today.
  // captureIgnoredSendFailed: the ignore list could not be sent to the
  // clipboard watcher, also on the one retry (never an app id).
  captureSkippedIgnoredApp,
  capturePaused,
  captureResumed,
  captureSourceUnknown,
  captureIgnoredSendFailed,

  // M1.7 settings and expiry (design note, "Observability"): numbers only,
  // never text, a path or an item id. historyExpired carries how many items
  // auto-delete removed; loginItemFailed an OS error number.
  historyExpired,
  historyExpiryFailed,
  settingSaveFailed,
  loginItemOn,
  loginItemOff,
  loginItemFailed,
  loginItemNeedsApproval,

  // M1.8 your data (design note, "Observability"): numbers only, never a
  // file name, a path or any text from a file. The log takes one number,
  // so the counts are on separate codes: dataExported snippets,
  // dataExportedHistory history items; dataImported snippets added,
  // dataImportedHistory history items added, dataImportSkipped items not
  // added (already here or past auto-delete). importRejected carries the
  // reason number (1 too large, 2 not UTF-8, 3 not JSON, 4 too deep, 5
  // another format, 6 newer version, 7 an item breaks a rule);
  // exportFailed, deleteEverythingFailed and deleteFileFailed an OS error
  // number.
  dataExported,
  dataExportedHistory,
  dataImported,
  dataImportedHistory,
  dataImportSkipped,
  importRejected,
  importFailed,
  exportFailed,
  deleteEverythingDone,
  deleteEverythingFailed,
  deleteFileFailed,

  // W7, third round: the Windows paste trace (windows/runner/picker_policy.h,
  // TraceStep), one line per step of each paste, debug builds only. Numbers
  // only, never text, a window or an app: times in ms from the start of the
  // paste unless said otherwise, -1 for "never" or "not at all".
  // pasteTraceWrite: ms the write took, -1 failed. pasteTraceActivate: 1
  // SetForegroundWindow taken, 0 refused, -1 no target. pasteTraceHide: the
  // picker hidden. pasteTraceLevel: 0 send, 1 administrator window, 2
  // unknown. pasteTraceFront: first in front. pasteTraceFocus: first active
  // with a focus window. pasteTraceFocusMoves: times that focus changed or
  // went before it held. pasteTraceSteady: held for 100 ms.
  // pasteTraceFocusOnFrame: 1 the focus that held is the window itself, 0 a
  // window inside it. pasteTraceModifiers: ms waited for the keys, -1 still
  // held. pasteTraceWatcher: ms Kusunga's watcher took to read the pick, -1
  // unread (no change, Kusunga's own change such as a snippet, capture paused,
  // or the clipboard locked). pasteTraceClipboard: ms waited for a free
  // clipboard, -1 still open. pasteTraceClipboardError: Windows' error from
  // OpenClipboard. pasteTraceFocusState: the last look (0 ready, 1 not in
  // front, 2 no thread info, 3 another window active, 4 no focus window, 5
  // another focus window), or 6: a focus window, but none held still in time,
  // or 7: a modifier key down again right before sending (copy only).
  // pasteTraceSent: key events Windows took, of 4.
  // pasteTraceSendError: Windows' error when it took fewer. pasteTraceResult:
  // 0 pasted, 2 focus timeout, 3 target gone, 4 administrator window, 5 copy
  // only, 6 failed. pasteTraceEnd: the answer was ready.
  pasteTraceWrite,
  pasteTraceActivate,
  pasteTraceHide,
  pasteTraceLevel,
  pasteTraceFront,
  pasteTraceFocus,
  pasteTraceFocusMoves,
  pasteTraceSteady,
  pasteTraceFocusOnFrame,
  pasteTraceModifiers,
  pasteTraceWatcher,
  pasteTraceClipboard,
  pasteTraceClipboardError,
  pasteTraceFocusState,
  pasteTraceSent,
  pasteTraceSendError,
  pasteTraceResult,
  pasteTraceEnd,
}

abstract interface class ErrorLog {
  /// [detail] is an optional error number (for example a SQLite result code).
  void log(LogCode code, [int? detail]);
}

/// Appends `time code detail` lines to a file and keeps it under 1 MB by
/// moving the old file to `<name>.1` (one old file is kept). A logging failure
/// is swallowed: the log must never crash the app.
///
/// The file is opened for each line, in append mode, so two writers (two
/// Kusunga processes) never overwrite each other's lines (BUG-L4), and a log
/// deleted or moved from outside starts again at its path (BUG-L2). Right
/// before every open, also after a rotation, the path is checked: a link put
/// in place of the log is never written through (BUG-P2 late link).
///
/// If the rotation cannot rename (`.1` is a folder, or locked), lines keep
/// going to the live file (BUG-L3); at twice the limit it starts over, so it
/// never grows past 2 MB.
class FileErrorLog implements ErrorLog {
  FileErrorLog(this.file, {DateTime Function()? now, this.maxBytes = 1000000})
    : _now = now ?? DateTime.now;

  final File file;
  final int maxBytes;
  final DateTime Function() _now;

  @override
  void log(LogCode code, [int? detail]) {
    try {
      final line =
          '${_now().toUtc().toIso8601String()} ${code.name}'
          '${detail == null ? '' : ' $detail'}\n';
      if (FileSystemEntity.isLinkSync(file.path)) return;
      var mode = FileMode.append;
      if (file.existsSync()) {
        final size = file.lengthSync();
        if (size >= maxBytes) {
          try {
            file.renameSync('${file.path}.1');
          } catch (_) {
            if (size >= 2 * maxBytes) mode = FileMode.write;
          }
          if (FileSystemEntity.isLinkSync(file.path)) return;
        }
      }
      file.writeAsStringSync(line, mode: mode);
    } catch (_) {
      // Nothing sensible to do: never throw from the log.
    }
  }

  /// Nothing is kept open; kept so callers can say they are done.
  void close() {}
}

class NullErrorLog implements ErrorLog {
  const NullErrorLog();
  @override
  void log(LogCode code, [int? detail]) {}
}

/// A log that can be used before the log file is known (the data folder is
/// found asynchronously). Codes sent early wait, at most 20 of them, and are
/// written in order when the real log is attached. Used once only: a second
/// [attach] is ignored.
class DeferredErrorLog implements ErrorLog {
  /// [mirror] (the unified log) gets every code at once; the file log, once it
  /// is known, gets the ones that waited.
  DeferredErrorLog({this.mirror});

  static const maxWaiting = 20;
  final ErrorLog? mirror;

  ErrorLog? _real;
  final _waiting = <(LogCode, int?)>[];

  /// Delete everything (M1.8): from now on nothing reaches the log file,
  /// which is about to be deleted, so no line can bring it back. The mirror
  /// still gets every code.
  void stopFile() {
    _stopped = true;
    _real = null;
    _waiting.clear();
  }

  var _stopped = false;

  void attach(ErrorLog real) {
    if (_stopped || _real != null) return;
    _real = real;
    for (final (code, detail) in _waiting) {
      real.log(code, detail);
    }
    _waiting.clear();
  }

  @override
  void log(LogCode code, [int? detail]) {
    mirror?.log(code, detail);
    if (_stopped) return;
    final real = _real;
    if (real != null) {
      real.log(code, detail);
      return;
    }
    _waiting.add((code, detail));
    if (_waiting.length > maxWaiting) _waiting.removeAt(0);
  }
}
