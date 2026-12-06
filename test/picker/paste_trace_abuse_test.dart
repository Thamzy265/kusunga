// W7 (third round), tester probes: the Windows paste trace comes over the real
// channel into the real controller, and whatever Windows' side (or anything
// else on the channel) sends, the log gets log codes and whole numbers and
// nothing else. A trace that is not exactly that is dropped whole.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/picker/channel_picker_port.dart';
import 'package:kusunga/picker/picker_controller.dart';

import '../support/fakes.dart';
import '../support/source_text.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.wnasoni.kusunga/picker');

  late FakeLog log;

  setUp(() {
    log = FakeLog();
    messenger.setMockMethodCallHandler(channel, (_) async => null);
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> send(Object? args) => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall('pasteTrace', args)),
    (_) {},
  );

  Future<PickerController> started({bool logPasteTrace = true}) async {
    final c = PickerController(
      port: ChannelPickerPort(channel: channel),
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

  test(
    'a good trace goes channel to log: codes and numbers, in order',
    () async {
      await started();
      await send([
        ['pasteTraceWrite', 3],
        ['pasteTraceFocus', -1],
        ['pasteTraceClipboardError', 5],
        ['pasteTraceResult', 0],
        ['pasteTraceEnd', 150],
      ]);
      expect(log.codes, [
        LogCode.pasteTraceWrite,
        LogCode.pasteTraceFocus,
        LogCode.pasteTraceClipboardError,
        LogCode.pasteTraceResult,
        LogCode.pasteTraceEnd,
      ]);
      expect(log.details, [3, -1, 5, 0, 150]);
    },
  );

  test('every int32 is a number the trace may carry', () async {
    await started();
    await send([
      ['pasteTraceWrite', 0],
      ['pasteTraceHide', -2147483648],
      ['pasteTraceEnd', 2147483647],
    ]);
    expect(log.details, [0, -2147483648, 2147483647]);
  });

  test('every malformed trace is dropped whole: nothing is logged', () async {
    await started();
    final bad = <Object?>[
      // Not a list of steps.
      null,
      true,
      0,
      3.5,
      'pasteTraceEnd',
      <Object?, Object?>{'pasteTraceEnd': 1},
      {'steps': []},
      // The wrong number of steps.
      <Object?>[],
      List.filled(33, ['pasteTraceEnd', 1]),
      List.filled(1000, ['pasteTraceEnd', 1]),
      // A step that is not a pair.
      [null],
      [[]],
      [
        ['pasteTraceEnd'],
      ],
      [
        ['pasteTraceEnd', 1, 2],
      ],
      ['pasteTraceEnd'],
      [
        {'pasteTraceEnd': 1},
      ],
      // The wrong types inside a pair.
      [
        [null, 1],
      ],
      [
        [1, 1],
      ],
      [
        [
          ['pasteTraceEnd'],
          1,
        ],
      ],
      [
        [
          {'name': 'pasteTraceEnd'},
          1,
        ],
      ],
      [
        ['pasteTraceEnd', null],
      ],
      [
        ['pasteTraceEnd', true],
      ],
      [
        ['pasteTraceEnd', 1.0],
      ],
      [
        ['pasteTraceEnd', double.nan],
      ],
      [
        ['pasteTraceEnd', double.infinity],
      ],
      [
        ['pasteTraceEnd', '1'],
      ],
      [
        ['pasteTraceEnd', 'call me on 07700 900123'],
      ],
      [
        [
          'pasteTraceEnd',
          [1],
        ],
      ],
      [
        [
          'pasteTraceEnd',
          {'a': 1},
        ],
      ],
      [
        [
          'pasteTraceEnd',
          Uint8List.fromList([1, 2]),
        ],
      ],
      // Nested lists.
      [
        [
          [
            ['pasteTraceEnd', 1],
          ],
        ],
      ],
      [
        [
          'pasteTraceEnd',
          [
            ['pasteTraceEnd', 1],
          ],
        ],
      ],
      // Names that are not trace codes, whatever they look like.
      [
        ['', 1],
      ],
      [
        [' pasteTraceEnd', 1],
      ],
      [
        ['pasteTraceEnd ', 1],
      ],
      [
        ['pasteTraceEnd\n', 1],
      ],
      [
        ['pastetraceend', 1],
      ],
      [
        ['PASTETRACEEND', 1],
      ],
      [
        ['pasteTrace', 1],
      ],
      [
        ['pasteTraceEnd2', 1],
      ],
      [
        ['LogCode.pasteTraceEnd', 1],
      ],
      [
        ['pasteSource', 1],
      ],
      [
        ['pasteCopyOnly', 1],
      ],
      [
        ['clipboard text the user copied', 1],
      ],
      [
        ['C:\\Users\\someone\\Documents', 1],
      ],
      [
        ['pasteTraceEnd\u0000', 1],
      ],
      // One bad step anywhere spoils the rest, first, middle or last.
      [
        ['secret', 1],
        ['pasteTraceEnd', 1],
      ],
      [
        ['pasteTraceWrite', 1],
        ['secret', 1],
        ['pasteTraceEnd', 1],
      ],
      [
        ['pasteTraceWrite', 1],
        ['pasteTraceEnd', 'x'],
      ],
    ];
    for (final trace in bad) {
      await send(trace);
    }
    expect(log.codes, isEmpty, reason: 'a malformed trace was logged');
    expect(log.details, isEmpty);
  });

  test('a bad trace does not spoil the next good one', () async {
    await started();
    await send([
      ['secret', 1],
    ]);
    await send([
      ['pasteTraceResult', 5],
      ['pasteTraceEnd', 7],
    ]);
    expect(log.codes, [LogCode.pasteTraceResult, LogCode.pasteTraceEnd]);
    expect(log.details, [5, 7]);
  });

  test('a trace never reaches the log when the controller has it off (a '
      'release build)', () async {
    await started(logPasteTrace: false);
    await send([
      ['pasteTraceResult', 0],
      ['pasteTraceEnd', 1],
    ]);
    expect(log.codes, isEmpty);
  });

  test(
    'every logged line is a trace code with a whole number or none',
    () async {
      await started();
      await send([
        for (final c in LogCode.values)
          if (c.name.startsWith('pasteTrace')) [c.name, 1],
      ]);
      expect(log.codes.length, 18);
      for (final c in log.codes) {
        expect(c.name, startsWith('pasteTrace'));
      }
      for (final d in log.details) {
        expect(d, isA<int>());
      }
    },
  );

  test('the trace does not touch the paste in progress or the toast', () async {
    final c = await started();
    var notified = 0;
    c.addListener(() => notified++);
    await send([
      ['pasteTraceResult', 5],
      ['pasteTraceEnd', 7],
    ]);
    await send([
      ['secret', 1],
    ]);
    expect(notified, 0);
    expect(c.toast, isNull);
  });

  group('release builds', () {
    test('the controller turns the trace on only through kDebugMode', () {
      final src = readSource('lib/picker/picker_controller.dart');
      expect(src, contains('this.logPasteTrace = kDebugMode,'));
      expect(
        RegExp(r'if \(!logPasteTrace\) return;').allMatches(src).length,
        1,
      );
    });

    test('nothing in lib/ turns it on by hand', () {
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (f.path.endsWith('picker_controller.dart')) continue;
        expect(
          readSource(f.path),
          isNot(contains('logPasteTrace')),
          reason: '${f.path} sets logPasteTrace',
        );
      }
    });

    test('the trace is the only thing the controller logs from a '
        'PasteTraced, and only under that switch', () {
      final src = readSource('lib/picker/picker_controller.dart');
      final at = src.indexOf('case PasteTraced(:final steps):');
      expect(at, greaterThan(0));
      final end = src.indexOf('}\n  }', at);
      final body = src.substring(at, end);
      expect(body, contains('if (!logPasteTrace) return;'));
      expect(RegExp(r'_log\.log\(').allMatches(body).length, 1, reason: body);
      expect(body, contains('_log.log(code, value);'));
    });

    test('a trace step carries a LogCode and an int, never a string', () {
      final src = readSource('lib/picker/picker_port.dart');
      expect(src, contains('final List<(LogCode, int)> steps;'));
    });
  });
}
