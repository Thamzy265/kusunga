// M1.14: a quit asks about an unsaved snippet edit only if main.dart gives
// the editor and the quit flow the same guard, and Delete everything must
// quit without asking. A guard on the app's wiring, which the tests of
// QuitFlow and the editor can't see.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final main = File('lib/main.dart').readAsStringSync();

  /// The arguments of the call that starts with [open].
  String call(String open) {
    final start = main.indexOf(open);
    expect(start, isNonNegative, reason: open);
    var depth = 0;
    for (var i = start + open.length - 1; i < main.length; i++) {
      if (main[i] == '(') depth++;
      if (main[i] == ')' && --depth == 0) return main.substring(start, i);
    }
    fail('no end: $open');
  }

  test('the editor and the quit flow share one guard', () {
    expect(RegExp(r'= QuitGuard\(\)').allMatches(main), hasLength(1));
    expect(call('KusungaApp('), contains('quitGuard: quitGuard'));
    expect(call('QuitFlow('), contains('guard: quitGuard'));
  });

  test('the question is shown with the same step as Open Kusunga', () {
    const step = 'window.openFromTray(picker.prepareManageWindow)';
    expect(call('QuitFlow('), contains('showWindow: () => $step'));
    expect(call('TrayService('), contains(step));
  });

  test('Delete everything quits without asking; tray Quit asks', () {
    expect(main, contains('quitApp = () => quit.quitNow()'));
    expect(call('TrayService('), contains('quit.quitFromTray()'));
  });

  // Without it no key reaches the question while accessibility is on (F1).
  // What the window does with the view: WindowKeyboardTests (Swift).
  test('the Mac window knows the Flutter view, to give it the keyboard', () {
    final window = File(
      'macos/Runner/MainFlutterWindow.swift',
    ).readAsStringSync();
    final set = window.indexOf(
      RegExp(
        r'^    flutterView = flutterViewController\.registrar\(.*\)\.view$',
        multiLine: true,
      ),
    );
    expect(set, isNonNegative);
    expect(
      set,
      greaterThan(window.indexOf('contentViewController = ')),
      reason: 'the view is in the window by then',
    );
  });
}
