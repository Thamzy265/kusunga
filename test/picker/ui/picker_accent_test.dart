// M1.15 F2: a Mac accent that waits for its letter (Option+E) is in the
// picker's search field. Esc and Enter then still work the first time. Flutter
// gets the key first, then macOS finishes the accent and sends the key's own
// command: these tests send the same messages.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/picker/picker_controller.dart';

import '../../support/whole_app.dart';

void main() {
  void testMac(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(
        name,
        body,
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

  Future<WholeApp> picker(WidgetTester tester) async {
    final app = WholeApp(tester);
    await app.show();
    app.source.copy('~/notes');
    await app.openPicker();
    return app;
  }

  /// [text] is in the search field; the accent at its end waits, or not.
  Future<void> type(
    WidgetTester tester,
    String text, {
    required bool waits,
  }) async {
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: waits
            ? TextRange(start: text.length - 1, end: text.length)
            : TextRange.empty,
      ),
    );
    await tester.pump();
  }

  /// The command macOS makes of a key that the text input got.
  Future<void> command(WidgetTester tester, String selector) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.textInput.name,
      SystemChannels.textInput.codec.encodeMethodCall(
        MethodCall('TextInputClient.performSelectors', [
          -1, // The field that has the keyboard, in a test.
          [selector],
        ]),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  testMac('Esc closes the picker, but not while an input method composes', (
    tester,
  ) async {
    final app = await picker(tester);
    await type(tester, '´', waits: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    // Japanese, for one, only takes back its own text here.
    expect(app.picker.mode, WindowMode.picker);

    await type(tester, '´', waits: false);
    await command(tester, 'cancelOperation:');
    expect(app.picker.mode, WindowMode.manage);
    expect(app.port.calls.where((c) => c == 'close'), hasLength(1));
  });

  testMac('Enter pastes the row the accent found, once', (tester) async {
    final app = await picker(tester);
    await type(tester, '~', waits: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(app.port.pastes, isEmpty);

    await type(tester, '~', waits: false);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect([for (final p in app.port.pastes) p.text], ['~/notes']);
  });
}
