import 'dart:async';

import 'package:flutter/services.dart';

import '../log/app_log.dart';
import 'picker_port.dart';
import 'shortcut.dart';

/// Talks to the native picker code (Swift on Mac, C++ on Windows).
///
/// Method channel `com.wnasoni.kusunga/picker`.
/// Dart to native:
///  - `registerShortcut {key, modifiers}` answers `ok`, `taken` or `invalid`;
///    `key` is `a`..`z`, `0`..`9`, `f1`..`f12` or `space`; `modifiers` are
///    `ctrl`, `alt`, `shift`, `meta`;
///  - `unregisterShortcut`, `openPicker`, `closePicker`, `showToast`,
///    `hideToast`;
///  - `paste {text, post, skipHistory}` answers `pasted`, `noPermission`, `focusTimeout`,
///    `targetGone`, `targetElevated`, `copyOnly` or `failed`;
///  - `canPost` and `requestPostAccess` answer a bool; `permissionSnapshot`
///    answers a number (bit 1 post allowed, 2 accessibility trusted, 4 listen
///    allowed) for the log; `paste` may also answer `pastedForced` (debug).
/// Native to Dart: `shortcutPressed` (native shows the picker
/// when Dart has answered) and `dismissed`; Windows debug builds also send
/// `pasteTrace` `[[name, number], ...]` after each paste (W7), each name a
/// `pasteTrace...` log code and each number an int32. A trace that is
/// anything else is dropped whole.
class ChannelPickerPort implements PickerPort {
  ChannelPickerPort({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('com.wnasoni.kusunga/picker') {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final _events = StreamController<PickerNativeEvent>.broadcast(sync: true);

  @override
  Stream<PickerNativeEvent> get events => _events.stream;

  Future<Object?> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'shortcutPressed':
        _events.add(const ShortcutPressed());
      case 'dismissed':
        _events.add(const PickerDismissed());
      case 'pasteTrace':
        final steps = _traceSteps(call.arguments);
        if (steps != null) _events.add(PasteTraced(steps));
    }
    return null;
  }

  /// The most steps a trace may have: the flow has 18, each at most once.
  static const maxTraceSteps = 32;

  /// The numbers a step may carry: the int32 range, all the bridge sends
  /// (picker_bridge.cpp). A wider number did not come from the bridge, and
  /// could hold up to eight characters of text (W7-T1).
  static const minTraceNumber = -0x80000000;
  static const maxTraceNumber = 0x7FFFFFFF;

  static final _traceCodes = {
    for (final c in LogCode.values)
      if (c.name.startsWith('pasteTrace')) c.name: c,
  };

  /// The steps of a `pasteTrace` call, or null unless every one is a
  /// `[name, number]` pair whose name is a trace code and whose number is in
  /// the int32 range: no string reaches the log this way, and no number the
  /// bridge could not have sent.
  static List<(LogCode, int)>? _traceSteps(Object? arguments) {
    if (arguments is! List ||
        arguments.isEmpty ||
        arguments.length > maxTraceSteps) {
      return null;
    }
    final steps = <(LogCode, int)>[];
    for (final step in arguments) {
      if (step is! List || step.length != 2) return null;
      final [name, value] = step;
      final code = name is String ? _traceCodes[name] : null;
      if (code == null ||
          value is! int ||
          value < minTraceNumber ||
          value > maxTraceNumber) {
        return null;
      }
      steps.add((code, value));
    }
    return steps;
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<ShortcutRegistration> registerShortcut(PickerShortcut shortcut) async {
    final reply = await _invoke<Object?>('registerShortcut', {
      'key': shortcut.key,
      'modifiers': [
        for (final m in ShortcutModifier.values)
          if (shortcut.modifiers.contains(m)) m.name,
      ],
    });
    return switch (reply) {
      'ok' => ShortcutRegistration.registered,
      'taken' => ShortcutRegistration.taken,
      _ => ShortcutRegistration.failed,
    };
  }

  @override
  Future<void> unregisterShortcut() => _invoke<void>('unregisterShortcut');

  @override
  Future<void> openPicker() => _invoke<void>('openPicker');

  @override
  Future<void> closePicker() => _invoke<void>('closePicker');

  @override
  Future<PasteOutcome> paste(
    String text, {
    required bool post,
    bool skipHistory = false,
  }) async {
    final reply = await _invoke<Object?>('paste', {
      'text': text,
      'post': post,
      'skipHistory': skipHistory,
    });
    return switch (reply) {
      'pasted' => PasteOutcome.pasted,
      'pastedForced' => PasteOutcome.pastedForced,
      'noPermission' => PasteOutcome.noPermission,
      'focusTimeout' => PasteOutcome.focusTimeout,
      'targetGone' => PasteOutcome.targetGone,
      'targetElevated' => PasteOutcome.targetElevated,
      'copyOnly' => PasteOutcome.copyOnly,
      _ => PasteOutcome.failed,
    };
  }

  @override
  Future<void> showToast() => _invoke<void>('showToast');

  @override
  Future<void> hideToast() => _invoke<void>('hideToast');

  @override
  Future<int?> permissionSnapshot() async {
    final reply = await _invoke<Object?>('permissionSnapshot');
    return reply is int ? reply : null;
  }

  @override
  Future<bool> canPost() async => await _invoke<Object?>('canPost') == true;

  @override
  Future<bool> requestPostAccess() async =>
      await _invoke<Object?>('requestPostAccess') == true;
}
