// M1.14: the names that AppDelegate.swift and app_lifecycle.dart share. The
// Swift tests cover the coordinator, not its wiring to AppKit and the channel,
// and a wrong name there would only show as a quit that never asks.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final swift = File('macos/Runner/AppDelegate.swift').readAsStringSync();
  final dart = File('lib/lifecycle/app_lifecycle.dart').readAsStringSync();

  test('every quit on a Mac asks Dart mayQuit, then flush', () {
    final start = swift.indexOf('func applicationShouldTerminate(_ sender');
    expect(start, isNonNegative);
    final body = swift.substring(
      start,
      swift.indexOf('return termination!.begin()', start),
    );
    for (final name in ['mayQuit', 'flush', 'quitStopped']) {
      expect(body, contains('invokeMethod("$name"'), reason: name);
      expect(dart, contains("case '$name':"), reason: name);
    }
    expect(body, contains('timeout: 3)'));
  });

  test('the quit is cancelled before Dart is told to ask, so the window '
      'never shows inside a quit that is still waiting', () {
    final cancel = swift.indexOf('reply(toApplicationShouldTerminate: false)');
    expect(cancel, isNonNegative);
    expect(swift.indexOf('"quitStopped"'), greaterThan(cancel));
  });
}
