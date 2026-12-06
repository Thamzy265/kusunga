// The Windows paste trace (W7, third round): what the paste flow did, step by
// step, as log codes and numbers. The controller writes it to the log in
// debug builds (the PM's CI build is one), and only codes and numbers.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/picker/picker_controller.dart';

import '../support/fakes.dart';
import 'fake_picker_port.dart';

void main() {
  late FakePickerPort port;
  late FakeLog log;

  const steps = [
    (LogCode.pasteTraceWrite, 2),
    (LogCode.pasteTraceActivate, 1),
    (LogCode.pasteTraceSteady, 150),
    (LogCode.pasteTraceFocusState, 0),
    (LogCode.pasteTraceSent, 4),
    (LogCode.pasteTraceResult, 0),
    (LogCode.pasteTraceEnd, 151),
  ];

  setUp(() {
    port = FakePickerPort();
    log = FakeLog();
  });

  Future<PickerController> started({bool? logPasteTrace}) async {
    final c = logPasteTrace == null
        ? PickerController(port: port, log: log, isMac: false)
        : PickerController(
            port: port,
            log: log,
            isMac: false,
            logPasteTrace: logPasteTrace,
          );
    addTearDown(c.dispose);
    await c.start();
    log.codes.clear();
    log.details.clear();
    return c;
  }

  test('each step is logged in order, as its code and its number', () async {
    await started(logPasteTrace: true);
    port.trace(steps);
    expect(log.codes, [for (final (code, _) in steps) code]);
    expect(log.details, [for (final (_, value) in steps) value]);
  });

  test('each paste logs its own trace', () async {
    await started(logPasteTrace: true);
    port.trace(steps);
    port.trace(const [(LogCode.pasteTraceResult, 2)]);
    expect(log.codes.length, steps.length + 1);
    expect(log.codes.last, LogCode.pasteTraceResult);
    expect(log.details.last, 2);
  });

  test('switched off, nothing is logged', () async {
    await started(logPasteTrace: false);
    port.trace(steps);
    expect(log.codes, isEmpty);
  });

  test('on by default in debug builds only', () async {
    final c = await started();
    expect(c.logPasteTrace, kDebugMode);
  });

  test('after dispose, a late trace logs nothing', () async {
    final c = PickerController(
      port: port,
      log: log,
      isMac: false,
      logPasteTrace: true,
    );
    await c.start();
    log.codes.clear();
    c.dispose();
    port.trace(steps);
    expect(log.codes, isEmpty);
  });

  test('a trace changes nothing else: no mode, no toast, no notify', () async {
    final c = await started(logPasteTrace: true);
    var notified = 0;
    c.addListener(() => notified++);
    final calls = port.calls.length;
    port.trace(steps);
    expect(c.mode, WindowMode.manage);
    expect(c.toast, isNull);
    expect(notified, 0);
    expect(port.calls.length, calls);
  });

  test('only trace codes are trace steps', () {
    final trace = [
      for (final c in LogCode.values)
        if (c.name.startsWith('pasteTrace')) c,
    ];
    expect(trace.length, 18);
    for (final c in trace) {
      expect(RegExp(r'^pasteTrace[A-Z][a-zA-Z]+$').hasMatch(c.name), isTrue);
    }
  });
}
