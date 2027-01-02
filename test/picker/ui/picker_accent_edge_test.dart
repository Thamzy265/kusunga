// M1.15 F2, the keys around an accent in the picker's search field. The order
// is the real one: Flutter is offered the key first, and only a key it leaves
// alone reaches macOS, which finishes the accent and then sends the key's own
// command (`performSelectors`, or the field's action for Enter).
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/picker/picker_controller.dart';

import '../../support/whole_app.dart';

void main() {
  final onWindows = TargetPlatformVariant.only(TargetPlatform.windows);
  const both = TargetPlatformVariant({
    TargetPlatform.macOS,
    TargetPlatform.windows,
  });

  Future<WholeApp> picker(
    WidgetTester tester, {
    List<String> copies = const ['a´b', 'newest'],
  }) async {
    final app = WholeApp(tester);
    await app.show(items: 0);
    copies.forEach(app.source.copy);
    await app.openPicker();
    return app;
  }

  Future<void> type(
    WidgetTester tester,
    String text, {
    bool waits = false,
    int marked = 1,
  }) async {
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: waits
            ? TextRange(start: text.length - marked, end: text.length)
            : TextRange.empty,
      ),
    );
    await tester.pump();
  }

  Future<void> command(WidgetTester tester, String selector) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.textInput.name,
      SystemChannels.textInput.codec.encodeMethodCall(
        MethodCall('TextInputClient.performSelectors', [
          -1,
          [selector],
        ]),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  Future<void> done(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  /// True if Flutter kept the key, so macOS never sees it.
  Future<bool> press(WidgetTester tester, LogicalKeyboardKey key) async {
    final kept = await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
    return kept;
  }

  List<String> pasted(WholeApp app) => [
    for (final p in app.port.pastes) p.text,
  ];
  int closes(WholeApp app) => app.port.calls.where((c) => c == 'close').length;
  bool searchHasFocus(WidgetTester tester) => tester
      .state<EditableTextState>(find.byType(EditableText).last)
      .widget
      .focusNode
      .hasPrimaryFocus;

  const keys = {
    'Esc': LogicalKeyboardKey.escape,
    'Enter': LogicalKeyboardKey.enter,
    'keypad Enter': LogicalKeyboardKey.numpadEnter,
  };

  for (final MapEntry(key: name, value: key) in keys.entries) {
    testWidgets(
      '$name is left to macOS while an accent or an input method composes',
      (tester) async {
        final app = await picker(tester);
        for (final (text, marked) in [('´', 1), ('にほん', 3)]) {
          await type(tester, text, waits: true, marked: marked);
          expect(await press(tester, key), isFalse, reason: text);
          expect(app.picker.mode, WindowMode.picker);
          expect(pasted(app), isEmpty);
          expect(closes(app), 0);
        }
      },
      variant: onMac,
    );

    testWidgets('$name without an accent stays with Flutter and acts once', (
      tester,
    ) async {
      final app = await picker(tester);
      // Kept, so macOS cannot send the command for it as well.
      expect(await press(tester, key), isTrue);
      final esc = key == LogicalKeyboardKey.escape;
      expect(closes(app), esc ? 1 : 0);
      expect(pasted(app), esc ? isEmpty : ['newest']);
    }, variant: onMac);
  }

  testWidgets('Esc with an accent pending closes once, and only the picker', (
    tester,
  ) async {
    final app = await picker(tester);
    await type(tester, '´', waits: true);
    await press(tester, LogicalKeyboardKey.escape);
    await type(tester, '´');
    await command(tester, 'cancelOperation:');
    // A second command, late: nothing is left to close.
    await command(tester, 'cancelOperation:');
    expect(app.picker.mode, WindowMode.manage);
    expect(closes(app), 1);
    expect(tester.takeException(), isNull);
  }, variant: onMac);

  testWidgets('a command for Esc does nothing while text is composed', (
    tester,
  ) async {
    final app = await picker(tester);
    await type(tester, 'にほん', waits: true, marked: 3);
    await command(tester, 'cancelOperation:');
    expect(app.picker.mode, WindowMode.picker);
    expect(closes(app), 0);
  }, variant: onMac);

  testWidgets('Enter with an accent pending pastes the row that is shown', (
    tester,
  ) async {
    final app = await picker(tester);
    await type(tester, '´', waits: true);
    expect(find.text('1 match'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.enter);
    await type(tester, '´');
    await done(tester);
    expect(pasted(app), ['a´b']);
  }, variant: onMac);

  testWidgets('Enter with an accent that matches nothing pastes nothing and '
      'the field keeps the keyboard', (tester) async {
    final app = await picker(tester);
    await type(tester, '˜', waits: true);
    await press(tester, LogicalKeyboardKey.enter);
    await type(tester, '˜');
    await done(tester);
    await done(tester);
    expect(pasted(app), isEmpty);
    expect(app.picker.mode, WindowMode.picker);
    expect(searchHasFocus(tester), isTrue);
    // The next Enter, with something to paste, still pastes it.
    await type(tester, '');
    await press(tester, LogicalKeyboardKey.enter);
    expect(pasted(app), ['newest']);
  }, variant: onMac);

  testWidgets('Enter with an accent pending in an empty list pastes nothing', (
    tester,
  ) async {
    final app = await picker(tester, copies: const []);
    await type(tester, '´', waits: true);
    await press(tester, LogicalKeyboardKey.enter);
    await type(tester, '´');
    await done(tester);
    expect(pasted(app), isEmpty);
    expect(searchHasFocus(tester), isTrue);
    expect(tester.takeException(), isNull);
  }, variant: onMac);

  testWidgets('Enter on the Snippets tab pastes the snippet, once', (
    tester,
  ) async {
    final app = await picker(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(tester, LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await type(tester, 'é', waits: true);
    await type(tester, '');
    await done(tester);
    expect(pasted(app), ['07700 900123']);
  }, variant: onMac);

  testWidgets('the field\'s Enter pastes the selected row, not the first', (
    tester,
  ) async {
    final app = await picker(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await done(tester);
    expect(pasted(app), ['a´b']);
  }, variant: onMac);

  testWidgets('on Windows the field has no Enter action of its own', (
    tester,
  ) async {
    final app = await picker(tester);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .onEditingComplete,
      isNull,
    );
    await done(tester);
    expect(pasted(app), isEmpty);
    expect(app.picker.mode, WindowMode.picker);
  }, variant: onWindows);

  // Review R4. After "a", Option+E and Down twice, Flutter's text input has
  // U+001F (the Down key) in place of the accent.
  group('invisible control characters', () {
    TextEditingValue search(WidgetTester tester) => tester
        .widget<EditableText>(find.byType(EditableText).last)
        .controller
        .value;

    Future<void> send(WidgetTester tester, TextEditingValue value) async {
      tester.testTextInput.updateEditingValue(value);
      await tester.pump();
    }

    /// Cmd+V, or Ctrl+V on Windows, with a made-up clipboard.
    Future<void> paste(WidgetTester tester, String text) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': text},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final ctrl = defaultTargetPlatform == TargetPlatform.windows;
      final modifier = ctrl
          ? LogicalKeyboardKey.controlLeft
          : LogicalKeyboardKey.metaLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
    }

    testWidgets('Down twice after an accent leaves nothing hidden in the '
        'search', (tester) async {
      final app = await picker(tester);
      await type(tester, 'a´', waits: true);
      await type(tester, 'a\u001F');
      expect(
        search(tester),
        const TextEditingValue(
          text: 'a',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      // macOS has the clean text as well, or it would come back.
      expect(tester.testTextInput.editingState!['text'], 'a');
      expect(find.text('1 match'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      expect(pasted(app), ['a´b']);
    }, variant: both);

    testWidgets('every one of them goes, and the cursor stays between the same '
        'letters', (tester) async {
      await picker(tester);
      final hidden = [
        for (var c = 0; c < 0x20; c++)
          if (c != 0x09 && c != 0x0A && c != 0x0D) c,
        0x7F,
      ];
      for (final c in hidden) {
        await type(tester, 'ab');
        final h = String.fromCharCode(c);
        await send(
          tester,
          TextEditingValue(
            text:
                'a$h$h'
                'b',
            selection: const TextSelection.collapsed(offset: 3),
          ),
        );
        expect(
          search(tester),
          const TextEditingValue(
            text: 'ab',
            selection: TextSelection.collapsed(offset: 1),
          ),
          reason: 'U+${c.toRadixString(16)}',
        );
      }
    }, variant: both);

    testWidgets('text that an input method composes, and a selection, stay as '
        'they are', (tester) async {
      await picker(tester);
      for (final value in const [
        TextEditingValue(
          text: 'a´',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: 2),
        ),
        TextEditingValue(
          text: 'xにほんy',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: 4),
        ),
        TextEditingValue(
          text: 'xにほんy',
          selection: TextSelection(baseOffset: 4, extentOffset: 1),
          composing: TextRange(start: 1, end: 4),
        ),
        TextEditingValue(
          text: '👩‍👩‍👧 \u{E9}e\u0301',
          selection: TextSelection(baseOffset: 0, extentOffset: 8),
        ),
      ]) {
        await send(tester, value);
        expect(search(tester), value);
      }
    }, variant: both);

    testWidgets('text pasted with a tab or a line break still finds its item', (
      tester,
    ) async {
      final app = await picker(
        tester,
        copies: const ['one\ttwo', 'three\r\nfour', 'newest'],
      );
      for (final (text, item) in const [
        ('one\ttwo', 'one\ttwo'),
        ('three\r\nfour', 'three\r\nfour'),
        ('newest\n', 'newest'),
      ]) {
        await type(tester, '');
        await paste(tester, text);
        expect(search(tester).text, text.replaceAll('\n', ''));
        expect(find.text('1 match'), findsOneWidget, reason: text);
        await press(tester, LogicalKeyboardKey.enter);
        expect(pasted(app).last, item);
        await app.openPicker();
      }
    }, variant: both);

    testWidgets('a paste of nothing but control characters changes neither the '
        'search nor the selected row', (tester) async {
      final app = await picker(tester, copies: const ['ab 1', 'ab 2']);
      await type(tester, 'ab');
      await press(tester, LogicalKeyboardKey.arrowDown);
      await paste(tester, '\u0001\u001F\u007F');
      expect(search(tester).text, 'ab');
      await press(tester, LogicalKeyboardKey.enter);
      expect(pasted(app), ['ab 1']);
    }, variant: both);

    testWidgets('undo does not bring a hidden character back', (tester) async {
      final app = await picker(tester);
      // Undo keeps what was there every 500 ms.
      await type(tester, 'a');
      await tester.pump(const Duration(seconds: 1));
      await send(
        tester,
        const TextEditingValue(
          text: 'a´\u001F',
          selection: TextSelection.collapsed(offset: 3),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await type(tester, 'a´z');
      await tester.pump(const Duration(seconds: 1));
      final ctrl = defaultTargetPlatform == TargetPlatform.windows;
      final modifier = ctrl
          ? LogicalKeyboardKey.controlLeft
          : LogicalKeyboardKey.metaLeft;
      for (final expected in ['a´', 'a']) {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
        expect(search(tester).text, expected);
        expect(find.text('1 match'), findsOneWidget, reason: expected);
      }
      await press(tester, LogicalKeyboardKey.enter);
      expect(pasted(app), ['a´b']);
    }, variant: both);

    testWidgets('one inside composed text goes, and the rest stays composed', (
      tester,
    ) async {
      await picker(tester);
      await send(
        tester,
        const TextEditingValue(
          text: 'xに\u001Fほy',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 1, end: 4),
        ),
      );
      expect(
        search(tester),
        const TextEditingValue(
          text: 'xにほy',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 1, end: 3),
        ),
      );
    }, variant: both);

    testWidgets('text copied with a colour code finds its item when pasted', (
      tester,
    ) async {
      const coloured = '\u001B[31mred';
      final app = await picker(tester, copies: const [coloured, 'newest']);
      await paste(tester, coloured);
      expect(search(tester).text, '[31mred');
      await press(tester, LogicalKeyboardKey.enter);
      expect(pasted(app), [coloured]);
    }, variant: both);

    testWidgets('the Snippets tab removes them too', (tester) async {
      final app = await picker(tester);
      final modifier = LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await press(tester, LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(modifier);
      await type(tester, 'Mob\u001F');
      expect(search(tester).text, 'Mob');
      expect(find.text('1 match'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      expect(pasted(app), ['07700 900123']);
    }, variant: both);
  });
}
