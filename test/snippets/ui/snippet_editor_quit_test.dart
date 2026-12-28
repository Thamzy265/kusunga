// M1.14 developer: a quit with an unsaved snippet edit asks first
// (docs/design/ask-before-quit.md; copy and focus in
// docs/ui/saved-snippets.md, "Quit dialog"). The real app, editor, picker
// controller and quit flow run here; only the native side is a fake.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/app.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/history/memory_history_store.dart';
import 'package:kusunga/lifecycle/app_lifecycle.dart';
import 'package:kusunga/lifecycle/quit_flow.dart';
import 'package:kusunga/lifecycle/quit_guard.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:material_ui/material_ui.dart';

import '../../picker/fake_picker_port.dart';
import '../../support/fakes.dart';

const _title = 'Save changes before you quit?';
const _text = "This snippet has changes that aren't saved.";
const _saveAndQuit = 'Save and quit';
const _quitWithout = 'Quit without saving';
const _keep = 'Keep editing';
const _quitSteps = ['stop tray', 'stop window', 'close history', 'native quit'];

void main() {
  const channel = MethodChannel('com.wnasoni.kusunga/lifecycle');
  late HistoryService history;
  late PickerController picker;
  late FakePickerPort port;
  late QuitFlow quit;
  late List<String> steps;
  late int id;

  setUp(() {
    steps = [];
    history = HistoryService(
      store: MemoryHistoryStore(),
      source: FakeClipboardSource(),
      log: const NullErrorLog(),
    )..start();
    addTearDown(history.dispose);
    id = history.snippets
        .save(name: 'Mobile', content: '07700 900123', type: SnippetType.phone)
        .id!;
  });

  Finder hook(String id) => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.identifier == id,
  );
  Finder field(String name) => find.descendant(
    of: hook('snippet-editor-$name'),
    matching: find.byType(TextField),
  );
  String textIn(WidgetTester tester, String name) =>
      tester.widget<TextField>(field(name)).controller!.text;
  bool focused(WidgetTester tester, String name) =>
      tester.widget<TextField>(field(name)).focusNode!.hasPrimaryFocus;
  bool keepHasFocus() =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<TextButton>()
          ?.child
          .toString() ==
      const Text(_keep).toString();

  /// The app as main.dart builds it, on the Snippets tab.
  Future<void> showApp(
    WidgetTester tester, {
    Size size = const Size(800, 632),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      steps.add('native ${call.method}');
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    port = FakePickerPort();
    picker = PickerController(port: port, log: FakeLog(), isMac: true);
    addTearDown(picker.dispose);
    await picker.start();
    await picker.attach(history);
    final guard = QuitGuard();
    quit = QuitFlow(
      lifecycle: AppLifecycle(),
      closeHistory: () async => steps.add('close history'),
      stopTray: () async => steps.add('stop tray'),
      stopWindow: () async => steps.add('stop window'),
      guard: guard,
      showWindow: () async {
        await picker.prepareManageWindow();
        steps.add('show window');
        return true;
      },
    );
    await tester.pumpWidget(
      KusungaApp(
        history: Future.value(history),
        picker: picker,
        quitGuard: guard,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(hook('main-tab-snippets'));
    await tester.pumpAndSettle();
  }

  Future<void> openEdit(WidgetTester tester) async {
    await tester.tap(find.textContaining('Mobile').first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    expect(hook('snippet-editor'), findsOneWidget);
  }

  Future<void> type(WidgetTester tester, String name, String text) async {
    await tester.enterText(field(name), text);
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> askToQuit(WidgetTester tester) async {
    unawaited(quit.quitFromTray());
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String button) async {
    await tester.tap(find.widgetWithText(TextButton, button));
    await tester.pumpAndSettle();
  }

  testWidgets('an unsaved edit: the window shows with the text intact and the '
      'question, with the focus on Keep editing', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);

    expect(steps, ['show window']);
    expect(find.text(_title), findsOneWidget);
    expect(find.text(_text), findsOneWidget);
    for (final label in [_saveAndQuit, _quitWithout, _keep]) {
      expect(find.widgetWithText(TextButton, label), findsOneWidget);
    }
    expect(keepHasFocus(), isTrue);
    expect(textIn(tester, 'content'), '07700 900999');
    // The question never quotes the snippet.
    final words = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data);
    expect(words, [_title, _text, _saveAndQuit, _quitWithout, _keep]);
  });

  testWidgets('Keep editing: back in the same field with the text intact, and '
      'a later quit asks again', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await choose(tester, _keep);
    expect(find.text(_title), findsNothing);
    expect(textIn(tester, 'content'), '07700 900999');
    expect(focused(tester, 'content'), isTrue);
    expect(steps, ['show window']);

    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('Esc is Keep editing, and does not reach the editor', (
    tester,
  ) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(find.text('Discard changes?'), findsNothing);
    expect(textIn(tester, 'content'), '07700 900999');
    expect(steps, ['show window']);
  });

  testWidgets('a click beside the question does nothing', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(steps, ['show window']);
  });

  testWidgets('Quit without saving: quits, and the saved snippet is '
      'unchanged', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await choose(tester, _quitWithout);
    expect(steps, ['show window', ..._quitSteps]);
    expect(history.snippets.textOf(id), '07700 900123');
    expect(find.text(_title), findsNothing, reason: 'it does not ask again');
  });

  testWidgets('Save and quit: saves, then quits', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window', ..._quitSteps]);
    expect(history.snippets.textOf(id), '07700 900999');
  });

  testWidgets('Save refused for an empty name: stays open with the message '
      'and the focus on Name; a later quit asks again', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'name', '');
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window']);
    expect(find.text(_title), findsNothing);
    expect(find.text('Enter a name.'), findsOneWidget);
    expect(focused(tester, 'name'), isTrue);
    expect(textIn(tester, 'content'), '07700 900999');
    expect(history.snippets.textOf(id), '07700 900123');

    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('Save fails (the snippet is gone): never a quit, the text is '
      'kept and the editor says so', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    history.snippets.delete(id);
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window']);
    expect(find.text("Couldn't save the snippet. Try again."), findsOneWidget);
    expect(textIn(tester, 'content'), '07700 900999');
  });

  testWidgets('nothing changed: the quit goes on with no question', (
    tester,
  ) async {
    await showApp(tester);
    await openEdit(tester);
    await askToQuit(tester);
    expect(find.text(_title), findsNothing);
    expect(steps, _quitSteps);
  });

  testWidgets('no editor open, or closed after an edit: no question', (
    tester,
  ) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await tester.tap(find.text('Save'));
    // Still closing: the save is done, so nothing is unsaved.
    await tester.pump(const Duration(milliseconds: 20));
    await askToQuit(tester);
    expect(find.text(_title), findsNothing);
    expect(steps, _quitSteps);
  });

  testWidgets('a second quit never opens a second question', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
    expect(steps, ['show window', 'show window']);
    expect(keepHasFocus(), isTrue);
  });

  testWidgets('"Discard changes?" is open: it stays, no second dialog, and '
      'the quit stops', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await askToQuit(tester);
    expect(find.text('Discard changes?'), findsOneWidget);
    expect(find.text(_title), findsNothing);
    expect(steps, ['show window']);

    // After Keep editing there, the next quit asks its own question.
    await choose(tester, _keep);
    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('the type menu is open: it closes, the question has the focus, '
      'and Save and quit still works', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await tester.tap(hook('snippet-editor-type'));
    await tester.pumpAndSettle();
    expect(find.text('Address'), findsOneWidget);
    await askToQuit(tester);
    expect(find.text('Address'), findsNothing);
    expect(find.text(_title), findsOneWidget);
    expect(keepHasFocus(), isTrue);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window', ..._quitSteps]);
    expect(history.snippets.textOf(id), '07700 900999');
  });

  testWidgets('the picker is open: it is put away first, and the question '
      'keeps the focus', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    port.press();
    await tester.pumpAndSettle();
    expect(picker.mode, WindowMode.picker);
    await askToQuit(tester);
    expect(picker.mode, WindowMode.manage);
    expect(port.calls, contains('close'));
    expect(keepHasFocus(), isTrue);
    expect(textIn(tester, 'content'), '07700 900999');
  });

  testWidgets('the picker opens over the question: a second quit puts it away '
      'and shows the same question, with its focus back', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    port.press();
    await tester.pumpAndSettle();
    await askToQuit(tester);
    expect(picker.mode, WindowMode.manage);
    expect(find.text(_title), findsOneWidget);
    expect(keepHasFocus(), isTrue);
  });

  testWidgets('a new snippet that was started is asked about too', (
    tester,
  ) async {
    await showApp(tester);
    await tester.tap(hook('snippet-new'));
    await tester.pumpAndSettle();
    await type(tester, 'name', 'Work');
    await type(tester, 'content', 'will@example.com');
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window', ..._quitSteps]);
    expect(history.snippets.items.map((s) => s.name), contains('Work'));
  });

  testWidgets('announced as a dialog with its title and text; each button has '
      'its own hook', (tester) async {
    final handle = tester.ensureSemantics();
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', '07700 900999');
    await askToQuit(tester);
    final node = tester.getSemantics(find.text(_title));
    expect(node.label, _title);
    expect(node.flagsCollection.namesRoute, isTrue);
    expect(find.bySemanticsLabel(_text), findsOneWidget);
    for (final id in ['save', 'discard', 'keep']) {
      expect(hook('quit-dialog-$id'), findsOneWidget);
    }
    handle.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final scale in [1.0, 2.0]) {
    testWidgets('fits the smallest window at ${scale}x text', (tester) async {
      await showApp(tester, size: const Size(360, 400), textScale: scale);
      await tester.tap(hook('snippet-new'));
      await tester.pumpAndSettle();
      await type(tester, 'name', 'Work');
      await askToQuit(tester);
      expect(tester.takeException(), isNull);
      for (final label in [_saveAndQuit, _quitWithout, _keep]) {
        expect(find.text(label).hitTestable(), findsOneWidget, reason: label);
      }
    });
  }
}
