// W7 (third round), finding W7-T1 (Low): the paste trace is [name, int32]
// pairs (picker_bridge.cpp casts to int32_t), but Dart takes any int. A 64-bit
// int holds eight characters of text, so "no text can reach the log" does not
// hold for a trace that did not come from the bridge. FAILS today: the repro.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/picker/channel_picker_port.dart';
import 'package:kusunga/picker/picker_controller.dart';

import '../support/fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.wnasoni.kusunga/picker');

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'a trace with a number that does not fit an int32 is dropped whole',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      final log = FakeLog();
      final c = PickerController(
        port: ChannelPickerPort(channel: channel),
        log: log,
        isMac: false,
        logPasteTrace: true,
      );
      addTearDown(c.dispose);
      await c.start();
      log.codes.clear();
      for (final huge in <int>[
        2147483648,
        -2147483649,
        4294967296,
        0x4142434445464748, // "ABCDEFGH"
        9007199254740991,
        -9223372036854775808,
      ]) {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('pasteTrace', [
              ['pasteTraceWrite', 1],
              ['pasteTraceEnd', huge],
            ]),
          ),
          (_) {},
        );
      }
      expect(log.codes, isEmpty);
    },
  );
}
