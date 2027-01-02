// M1.15 (b), F1: what had the focus goes away, or can't have it any more,
// while the picker or the toast shows. The keyboard must still work
// afterwards: Tab reaches something on what is on top, and a dialog's usual
// button has the focus.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/history/memory_history_store.dart';
import 'package:kusunga/history/pause_service.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/picker_port.dart';
import 'package:kusunga/picker/ui/picker_layer.dart';
import 'package:kusunga/picker/ui/picker_panel.dart';
import 'package:kusunga/theme/tokens.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/fakes.dart';
import '../../support/whole_app.dart';
import '../fake_picker_port.dart';

const _both = TargetPlatformVariant({
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

Future<void> _expectTabWorks(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pumpAndSettle();
  expect(
    FocusManager.instance.primaryFocus,
    isNot(isA<FocusScopeNode>()),
    reason: 'Tab reaches nothing: the keyboard is dead on the page',
  );
}

FocusNode? get _focus => FocusManager.instance.primaryFocus;

/// The label of the button that has the focus, if a button has it.
String? get _focused {
  final button = _focus?.context
      ?.findAncestorWidgetOfExactType<TextButton>()
      ?.child;
  return button is Text ? button.data : null;
}

/// A small page under the picker, where a test can take away or change
/// exactly what had the focus. Its buttons are "First" and "Second".
class _Small {
  _Small(this.tester);

  final WidgetTester tester;
  final port = FakePickerPort();
  final navigator = GlobalKey<NavigatorState>();
  late final picker = PickerController(port: port, log: FakeLog(), isMac: true);

  /// The second button's own node, which outlives the button.
  var node = FocusNode(debugLabel: 'second');
  var there = true;
  var enabled = true;
  late StateSetter _change;

  Future<void> show() async {
    addTearDown(picker.dispose);
    addTearDown(() => node.dispose());
    final source = FakeClipboardSource();
    final history = HistoryService(
      store: MemoryHistoryStore(),
      source: source,
      log: FakeLog(),
    )..start();
    addTearDown(history.dispose);
    source.copy('item');
    await picker.start();
    await picker.attach(history);
    await tester.pumpWidget(
      MaterialApp(
        theme: KusungaTokens.themeData(Brightness.light),
        navigatorKey: navigator,
        builder: (_, child) =>
            PickerLayer(picker: picker, navigator: navigator, child: child!),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, change) {
              _change = change;
              return Column(
                children: [
                  button('First'),
                  if (there)
                    TextButton(
                      focusNode: node,
                      onPressed: enabled ? () {} : null,
                      child: const Text('Second'),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  static Widget button(String label, {bool autofocus = false}) =>
      TextButton(autofocus: autofocus, onPressed: () {}, child: Text(label));

  void change(VoidCallback fn) => _change(fn);

  /// A question with "Delete" and, as its usual button, "Cancel".
  void ask({bool usual = true}) => showDialog<void>(
    context: navigator.currentContext!,
    builder: (_) => AlertDialog(
      actions: [
        button('Delete'),
        button('Cancel', autofocus: usual),
      ],
    ),
  );

  void pop() => navigator.currentState!.pop();

  Future<void> focusSecond() async {
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(_focused, 'Second');
  }

  Future<void> openPicker() async {
    port.press();
    await tester.pumpAndSettle();
    expect(find.byType(PickerPanel), findsOneWidget);
  }

  Future<void> esc() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(PickerPanel), findsNothing);
  }
}

void _smallTests() {
  /// What happens while the page is hidden, and the buttons that Tab may
  /// reach first afterwards.
  final gone = <(String, void Function(_Small), Set<String>)>[
    ('its button goes', (s) => s.change(() => s.there = false), {'First'}),
    (
      'its button is turned off',
      (s) => s.change(() => s.enabled = false),
      {'First'},
    ),
    (
      'its button gets another node',
      (s) {
        final old = s.node;
        addTearDown(old.dispose);
        s.change(() => s.node = FocusNode(debugLabel: 'new second'));
      },
      {'First', 'Second'},
    ),
    (
      'its page is replaced',
      (s) => s.navigator.currentState!.pushReplacement<void, void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(body: _Small.button('Other page')),
        ),
      ),
      {'Other page'},
    ),
    (
      'its button goes and a dialog without a usual button opens',
      (s) {
        s.change(() => s.there = false);
        s.ask(usual: false);
      },
      {'Delete', 'Cancel'},
    ),
  ];
  for (final (name, change, reaches) in gone) {
    testWidgets('$name behind the picker: Tab works', (tester) async {
      final s = _Small(tester);
      await s.show();
      await s.focusSecond();
      await s.openPicker();
      change(s);
      await tester.pumpAndSettle();
      await s.esc();
      await _expectTabWorks(tester);
      expect(reaches, contains(_focused));
    }, variant: _both);

    testWidgets('$name behind the toast after the picker: Tab works', (
      tester,
    ) async {
      final s = _Small(tester);
      await s.show();
      await s.focusSecond();
      await s.openPicker();
      s.port.pasteAnswer = PasteOutcome.focusTimeout;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(s.picker.mode, WindowMode.toast);
      change(s);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(s.picker.mode, WindowMode.manage);
      await _expectTabWorks(tester);
      expect(reaches, contains(_focused));
    }, variant: _both);

    testWidgets('$name, and the picker opens again before the focus is back: '
        'Tab works after it', (tester) async {
      final s = _Small(tester);
      await s.show();
      await s.focusSecond();
      await s.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.idle();
      expect(s.picker.mode, WindowMode.manage);
      change(s);
      s.port.press();
      await tester.pumpAndSettle();
      expect(find.byType(PickerPanel), findsOneWidget);
      await s.esc();
      await _expectTabWorks(tester);
      expect(reaches, contains(_focused));
    }, variant: _both);
  }

  testWidgets('a dialog opens over it behind the picker: Cancel has the focus, '
      'and after the dialog the button has it again', (tester) async {
    final s = _Small(tester);
    await s.show();
    await s.focusSecond();
    await s.openPicker();
    s.ask();
    await tester.pumpAndSettle();
    await s.esc();
    expect(_focused, 'Cancel');
    s.pop();
    await tester.pumpAndSettle();
    expect(_focused, 'Second');
  }, variant: _both);

  testWidgets('its button goes and a dialog opens behind the picker: Cancel '
      'has the focus, and after the dialog Tab works', (tester) async {
    final s = _Small(tester);
    await s.show();
    await s.focusSecond();
    await s.openPicker();
    s.change(() => s.there = false);
    s.ask();
    await tester.pumpAndSettle();
    await s.esc();
    expect(_focused, 'Cancel');
    s.pop();
    await tester.pumpAndSettle();
    await _expectTabWorks(tester);
    expect(_focused, 'First');
  }, variant: _both);

  for (final goes in [false, true]) {
    testWidgets('a dialog opens just before the focus comes back'
        '${goes ? ', and its button has gone' : ''}: Cancel has the '
        'focus', (tester) async {
      final s = _Small(tester);
      await s.show();
      await s.focusSecond();
      await s.openPicker();
      if (goes) s.change(() => s.there = false);
      await tester.pumpAndSettle();
      // In the frame that shows the page again, after it was built.
      tester.binding.addPostFrameCallback((_) => s.ask());
      await s.esc();
      expect(_focused, 'Cancel');
      s.pop();
      await tester.pumpAndSettle();
      await _expectTabWorks(tester);
    }, variant: _both);
  }

  testWidgets('its dialog closes behind the picker: the button before it has '
      'the focus', (tester) async {
    final s = _Small(tester);
    await s.show();
    await s.focusSecond();
    s.ask();
    await tester.pumpAndSettle();
    expect(_focused, 'Cancel');
    await s.openPicker();
    s.pop();
    await tester.pumpAndSettle();
    await s.esc();
    expect(_focused, 'Second');
  }, variant: _both);

  testWidgets('its dialog closes behind the picker, and the button before it '
      'is off: Tab works', (tester) async {
    final s = _Small(tester);
    await s.show();
    await s.focusSecond();
    s.ask();
    await tester.pumpAndSettle();
    await s.openPicker();
    s.pop();
    s.change(() => s.enabled = false);
    await tester.pumpAndSettle();
    await s.esc();
    await _expectTabWorks(tester);
    expect(_focused, 'First');
  }, variant: _both);

  testWidgets('its dialog is replaced by another behind the picker: that one '
      'starts on Cancel', (tester) async {
    final s = _Small(tester);
    await s.show();
    s.ask(usual: false);
    await tester.pumpAndSettle();
    await s.openPicker();
    s
      ..pop()
      ..ask();
    await tester.pumpAndSettle();
    await s.esc();
    expect(_focused, 'Cancel');
  }, variant: _both);

  testWidgets('nothing had the focus: Tab works on the page, and in a dialog '
      'Cancel has it', (tester) async {
    final s = _Small(tester);
    await s.show();
    _focus!.unfocus();
    await tester.pumpAndSettle();
    await s.openPicker();
    await s.esc();
    await _expectTabWorks(tester);
    s.ask();
    await tester.pumpAndSettle();
    _focus!.unfocus();
    await tester.pumpAndSettle();
    expect(_focused, isNull);
    await s.openPicker();
    await s.esc();
    expect(_focused, 'Cancel');
  }, variant: _both);
}

void main() {
  _smallTests();

  for (final (name, change) in <(String, void Function(WholeApp))>[
    (
      'its history row is deleted',
      (a) => a.history.delete(a.history.items.first.id),
    ),
    ('the whole history is cleared', (a) => a.history.clear()),
  ]) {
    testWidgets('$name behind the picker: Tab still works', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      app.followWindow();
      await tester.tap(find.textContaining('item 12'));
      await tester.pumpAndSettle();
      await app.openPicker();
      change(app);
      await tester.pumpAndSettle();
      await app.esc();
      app.expectMainPage();
      await _expectTabWorks(tester);
    }, variant: _both);
  }

  testWidgets('the focused Resume button goes (history resumes) behind the '
      'picker: Tab still works', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    app.followWindow();
    await app.history.pause.pause(PauseLength.values.first);
    await tester.pumpAndSettle();
    final label = find.descendant(
      of: app.hook('history-paused-resume'),
      matching: find.byType(Text),
    );
    Focus.of(tester.element(label.first)).requestFocus();
    await tester.pumpAndSettle();
    await app.openPicker();
    await app.history.pause.resume();
    await tester.pumpAndSettle();
    await app.esc();
    expect(app.hook('history-paused-resume'), findsNothing);
    await _expectTabWorks(tester);
  }, variant: _both);

  testWidgets('Delete everything finishes behind the picker: OK is there, has '
      'the focus and quits once', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    app.followWindow();
    await app.openDeleteEverything();
    await tester.tap(app.hook('delete-everything-confirm'));
    app.port.press();
    await app.settle();
    expect(find.byType(PickerPanel), findsOneWidget);
    expect(app.hook('delete-everything-ok'), findsNothing);
    expect(app.quits, 0);
    await app.esc();
    expect(app.hook('delete-everything-ok'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await app.settle();
    expect(app.quits, 1);
  }, variant: _both);

  testWidgets('the picker opens while Delete everything is at work: OK has the '
      'focus after it, and Enter quits once', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    app.followWindow();
    await app.openDeleteEverything();
    await tester.tap(app.hook('delete-everything-confirm'));
    await tester.pump();
    expect(find.text('Deleting…'), findsOneWidget);
    app.port.press();
    await app.settle();
    expect(find.byType(PickerPanel), findsOneWidget);
    await app.esc();
    expect(app.hook('delete-everything-ok'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await app.settle();
    expect(app.quits, 1);
  }, variant: _both);

  testWidgets('the edit is open and nothing has the focus: no field takes it, '
      'which would select its text, and Tab works', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    app.followWindow();
    await app.openEditor();
    _focus!.unfocus();
    await tester.pumpAndSettle();
    final before = _focus;
    final selection = app.text('name').selection;
    await app.openPicker();
    await app.esc();
    expect(_focus, same(before));
    expect(app.text('name').selection, selection);
    await _expectTabWorks(tester);
  }, variant: _both);

  group('Kusunga is in the background when the shortcut is pressed', () {
    // As on a real computer: then nothing in the window has the focus.
    void state(WidgetTester tester, AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);

    testWidgets('the caret comes back where it was', (tester) async {
      addTearDown(() => state(tester, AppLifecycleState.resumed));
      final app = WholeApp(tester);
      await app.show();
      app.followWindow();
      await app.openEditor();
      app.node('name').requestFocus();
      await tester.pumpAndSettle();
      const caret = TextSelection.collapsed(offset: 3);
      app.text('name').selection = caret;
      await tester.pumpAndSettle();
      state(tester, AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(app.node('name').hasFocus, isFalse);
      app.port.press();
      await tester.idle();
      state(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(PickerPanel), findsOneWidget);
      await app.esc();
      expect(app.node('name').hasPrimaryFocus, isTrue);
      expect(app.text('name').selection, caret);
    }, variant: _both);

    testWidgets('its row is deleted: Tab still works', (tester) async {
      addTearDown(() => state(tester, AppLifecycleState.resumed));
      final app = WholeApp(tester);
      await app.show();
      app.followWindow();
      await tester.tap(find.textContaining('item 12'));
      await tester.pumpAndSettle();
      state(tester, AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      app.port.press();
      await tester.idle();
      state(tester, AppLifecycleState.resumed);
      app.history.delete(app.history.items.first.id);
      await tester.pumpAndSettle();
      await app.esc();
      app.expectMainPage();
      await _expectTabWorks(tester);
    }, variant: _both);
  });
}
