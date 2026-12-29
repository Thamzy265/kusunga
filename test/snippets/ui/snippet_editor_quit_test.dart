// M1.14 developer: a quit with an unsaved snippet edit asks first
// (docs/design/ask-before-quit.md; copy and focus in
// docs/ui/saved-snippets.md, "Quit dialog"). The real app, editor, picker
// controller and quit flow run here; only the native side is a fake.
import 'dart:async';

import 'package:flutter/semantics.dart';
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
import 'package:kusunga/snippets/ui/quit_dialog.dart';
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

  for (final (platform, said) in [
    (TargetPlatform.macOS, ['$_title $_text']),
    (TargetPlatform.windows, <String>[]),
  ]) {
    testWidgets('the question is also sent as an announcement on a Mac only, '
        'where Flutter exposes no dialog: once, without the snippet '
        '(${platform.name})', (tester) async {
      final spoken = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
        SystemChannels.accessibility,
        (message) async {
          final m = message! as Map;
          if (m['type'] == 'announce') spoken.add(m['data']);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler(SystemChannels.accessibility, null),
      );
      await showApp(tester);
      await openEdit(tester);
      await type(tester, 'content', '07700 900999');
      expect(spoken, isEmpty);
      await askToQuit(tester);
      await askToQuit(tester);
      expect([for (final data in spoken) (data! as Map)['message']], said);
      for (final data in spoken) {
        // As the picker's toast: the window has often just come forward.
        expect((data! as Map)['assertiveness'], Assertiveness.assertive.index);
      }
    }, variant: TargetPlatformVariant.only(platform));
  }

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

  // Finding R1: a route that has just been pushed or popped takes or gives
  // back the keyboard only in the next frame. Until then the keys still go to
  // whatever had them before, so nothing may assume that it is on top.
  group('before the next frame', () {
    const discardTitle = 'Discard changes?';
    const edited = '07700 900999';
    const later = '07700 900555';

    /// Starts a quit and runs it as far as it gets without a frame.
    Future<void> quitWithoutFrame(WidgetTester tester) async {
      unawaited(quit.quitFromTray());
      await tester.idle();
    }

    Future<void> press(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      LogicalKeyboardKey? holding,
    }) async {
      if (holding != null) await tester.sendKeyDownEvent(holding);
      await tester.sendKeyEvent(key);
      if (holding != null) await tester.sendKeyUpEvent(holding);
      await tester.idle();
    }

    Future<void> esc(WidgetTester tester) =>
        press(tester, LogicalKeyboardKey.escape);
    Future<void> enter(WidgetTester tester) =>
        press(tester, LogicalKeyboardKey.enter);
    Future<void> cmdEnter(WidgetTester tester) => press(
      tester,
      LogicalKeyboardKey.enter,
      holding: LogicalKeyboardKey.metaLeft,
    );

    /// Gives the keyboard to the control behind [id].
    Future<void> focusOn(WidgetTester tester, Finder target) async {
      Focus.of(tester.element(target)).requestFocus();
      await tester.pump();
    }

    Future<void> focusButton(WidgetTester tester, String label) =>
        focusOn(tester, find.text(label).last);

    Future<void> focusType(WidgetTester tester) => focusOn(
      tester,
      find
          .descendant(
            of: hook('snippet-editor-type'),
            matching: find.byType(MouseRegion),
          )
          .first,
    );

    Future<void> startEdit(WidgetTester tester) async {
      await showApp(tester);
      await openEdit(tester);
      await type(tester, 'content', edited);
    }

    /// Exactly the quit question is open over the editor, nothing was saved
    /// and nothing was torn down.
    void expectOnlyTheQuestion(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(_title), findsOneWidget);
      expect(find.text('Address'), findsNothing);
      expect(hook('snippet-editor'), findsOneWidget);
      expect(textIn(tester, 'content'), edited);
      expect(history.snippets.textOf(id), '07700 900123');
      expect(steps.toSet(), {'show window'});
    }

    /// The editor is alone and works: a quit asks about text typed from now
    /// on, and Save saves it.
    Future<void> expectEditorWorks(WidgetTester tester) async {
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(hook('snippet-editor'), findsOneWidget);
      await type(tester, 'content', later);
      steps.clear();
      await askToQuit(tester);
      expect(steps, ['show window']);
      expect(find.text(_title), findsOneWidget);
      await choose(tester, _keep);
      await tester.tap(hook('snippet-editor-save'));
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsNothing);
      expect(history.snippets.textOf(id), later);
    }

    void expectMainWindow(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(hook('snippet-editor'), findsNothing);
      expect(hook('main-tab-snippets').hitTestable(), findsOneWidget);
    }

    for (final (label, key, holding) in [
      ('Esc', LogicalKeyboardKey.escape, null),
      ('Cmd+Enter', LogicalKeyboardKey.enter, LogicalKeyboardKey.metaLeft),
      ('Ctrl+Enter', LogicalKeyboardKey.enter, LogicalKeyboardKey.controlLeft),
      (
        'Cmd+numpad Enter',
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.metaLeft,
      ),
    ]) {
      testWidgets('a quit, then $label: only the quit question is open, and '
          'the editor still works after Keep editing', (tester) async {
        await startEdit(tester);
        await quitWithoutFrame(tester);
        await press(tester, key, holding: holding);
        await tester.pumpAndSettle();
        expectOnlyTheQuestion(tester);
        await choose(tester, _keep);
        await expectEditorWorks(tester);
      });

      testWidgets('a quit, then $label: Save and quit still saves and quits', (
        tester,
      ) async {
        await startEdit(tester);
        await quitWithoutFrame(tester);
        await press(tester, key, holding: holding);
        await tester.pumpAndSettle();
        expectOnlyTheQuestion(tester);
        await choose(tester, _saveAndQuit);
        expect(tester.takeException(), isNull);
        expect(history.snippets.textOf(id), edited);
        expect(steps, ['show window', ..._quitSteps]);
      });
    }

    for (final label in ['Cancel', 'Save']) {
      testWidgets('a quit, then Enter on the $label button does nothing', (
        tester,
      ) async {
        await startEdit(tester);
        await focusButton(tester, label);
        await quitWithoutFrame(tester);
        await enter(tester);
        await tester.pumpAndSettle();
        expectOnlyTheQuestion(tester);
        await choose(tester, _keep);
        await expectEditorWorks(tester);
      });
    }

    testWidgets('a quit, then Enter on the type field opens no menu over the '
        'question', (tester) async {
      await startEdit(tester);
      await focusType(tester);
      await quitWithoutFrame(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expectOnlyTheQuestion(tester);
      expect(keepHasFocus(), isTrue);
    });

    testWidgets('a quit with the type menu open, then Enter in the menu does '
        'not answer the question', (tester) async {
      await startEdit(tester);
      await focusType(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expect(find.text('Address'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await quitWithoutFrame(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expectOnlyTheQuestion(tester);
      await choose(tester, _keep);
      await expectEditorWorks(tester);
    });

    for (final (label, keep) in [('Enter', enter), ('Esc', esc)]) {
      testWidgets('$label keeps editing, then Enter again: the editor stays '
          'and works', (tester) async {
        await startEdit(tester);
        await askToQuit(tester);
        await keep(tester);
        await enter(tester);
        await tester.pumpAndSettle();
        await expectEditorWorks(tester);
      });
    }

    for (final label in [_quitWithout, _saveAndQuit]) {
      testWidgets('$label, then Enter and Esc again: quits once and closes '
          'nothing else', (tester) async {
        await startEdit(tester);
        await askToQuit(tester);
        await focusButton(tester, label);
        await enter(tester);
        await enter(tester);
        await esc(tester);
        await tester.pumpAndSettle();
        expectMainWindow(tester);
        expect(steps, ['show window', ..._quitSteps]);
        expect(
          history.snippets.textOf(id),
          label == _saveAndQuit ? edited : '07700 900123',
        );
      });
    }

    testWidgets('a refused Save and quit, then Enter again: the editor stays '
        'and works', (tester) async {
      await startEdit(tester);
      await type(tester, 'name', '');
      await askToQuit(tester);
      await focusButton(tester, _saveAndQuit);
      await enter(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expect(find.text('Enter a name.'), findsOneWidget);
      await type(tester, 'name', 'Mobile');
      await expectEditorWorks(tester);
    });

    for (final (label, again) in [('Esc', esc), ('Cmd+Enter', cmdEnter)]) {
      testWidgets('Esc, then $label: one "Discard changes?", nothing saved, '
          'and the editor works after Keep editing', (tester) async {
        await startEdit(tester);
        await esc(tester);
        await again(tester);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(discardTitle), findsOneWidget);
        expect(history.snippets.textOf(id), '07700 900123');
        await choose(tester, _keep);
        await expectEditorWorks(tester);
      });
    }

    testWidgets('Esc, then a quit: "Discard changes?" stays alone and the '
        'quit stops', (tester) async {
      await startEdit(tester);
      await esc(tester);
      await quitWithoutFrame(tester);
      await tester.pumpAndSettle();
      expect(find.text(discardTitle), findsOneWidget);
      expect(find.text(_title), findsNothing);
      expect(steps, ['show window']);
      await choose(tester, _keep);
      await expectEditorWorks(tester);
    });

    testWidgets('two quits: one question', (tester) async {
      await startEdit(tester);
      await quitWithoutFrame(tester);
      await quitWithoutFrame(tester);
      await tester.pumpAndSettle();
      expectOnlyTheQuestion(tester);
      expect(steps, ['show window', 'show window']);
      await choose(tester, _keep);
      await expectEditorWorks(tester);
    });

    testWidgets('Keep editing, then a quit: it asks again, once', (
      tester,
    ) async {
      await startEdit(tester);
      await askToQuit(tester);
      await enter(tester);
      await quitWithoutFrame(tester);
      await tester.pumpAndSettle();
      expectOnlyTheQuestion(tester);
      await choose(tester, _keep);
      await expectEditorWorks(tester);
    });

    testWidgets('Discard, then Enter again: closes the editor and nothing '
        'else', (tester) async {
      await startEdit(tester);
      await esc(tester);
      await tester.pumpAndSettle();
      await focusButton(tester, 'Discard');
      await enter(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expectMainWindow(tester);
      expect(history.snippets.textOf(id), '07700 900123');
    });

    testWidgets('Keep editing in "Discard changes?", then Enter again: the '
        'editor stays and works', (tester) async {
      await startEdit(tester);
      await esc(tester);
      await tester.pumpAndSettle();
      await enter(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      await expectEditorWorks(tester);
    });

    testWidgets('Discard, then a quit: quits with no question', (tester) async {
      await startEdit(tester);
      await esc(tester);
      await tester.pumpAndSettle();
      await focusButton(tester, 'Discard');
      await enter(tester);
      await quitWithoutFrame(tester);
      await tester.pumpAndSettle();
      expectMainWindow(tester);
      expect(steps, _quitSteps);
    });

    testWidgets('Esc twice with nothing changed closes the editor and nothing '
        'else', (tester) async {
      await showApp(tester);
      await openEdit(tester);
      await esc(tester);
      await esc(tester);
      await tester.pumpAndSettle();
      expectMainWindow(tester);
    });

    for (final (label, again) in [('Esc', esc), ('Cmd+Enter', cmdEnter)]) {
      testWidgets('Cmd+Enter, then $label: saved once, and only the editor '
          'closes', (tester) async {
        await startEdit(tester);
        await cmdEnter(tester);
        await again(tester);
        await tester.pumpAndSettle();
        expectMainWindow(tester);
        expect(history.snippets.textOf(id), edited);
      });
    }

    for (final (label, change, close) in [
      ('Save', true, cmdEnter),
      ('Cancel with nothing changed', false, esc),
    ]) {
      testWidgets('$label, then a quit: quits with no question', (
        tester,
      ) async {
        await showApp(tester);
        await openEdit(tester);
        if (change) await type(tester, 'content', edited);
        await close(tester);
        await quitWithoutFrame(tester);
        await tester.pumpAndSettle();
        expectMainWindow(tester);
        expect(steps, _quitSteps);
        expect(history.snippets.textOf(id), change ? edited : '07700 900123');
      });
    }

    for (final (label, next) in [('Esc', esc), ('Cmd+Enter', cmdEnter)]) {
      for (final change in [true, false]) {
        testWidgets('Enter on the type field, then $label '
            '(${change ? 'an edit' : 'nothing changed'}): only the menu is '
            'open, and the editor works', (tester) async {
          await showApp(tester);
          await openEdit(tester);
          if (change) await type(tester, 'content', edited);
          await focusType(tester);
          await enter(tester);
          await next(tester);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Address'), findsOneWidget);
          expect(find.byType(AlertDialog), findsNothing);
          expect(history.snippets.textOf(id), '07700 900123');
          await esc(tester);
          await tester.pumpAndSettle();
          expect(find.text('Address'), findsNothing);
          await expectEditorWorks(tester);
        });
      }
    }

    testWidgets('Enter twice on the type field opens one menu', (tester) async {
      await startEdit(tester);
      await focusType(tester);
      await enter(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expect(find.text('Address'), findsOneWidget);
      await tester.tap(find.text('Address'));
      await tester.pumpAndSettle();
      expect(find.text('Address'), findsOneWidget, reason: 'the type field');
      await expectEditorWorks(tester);
      expect(history.snippets.items.single.type, SnippetType.address);
    });

    // A screen reader presses a control as the last frame showed it, wherever
    // the keyboard is.
    group('a screen reader presses', () {
      Future<void> say(WidgetTester tester, String label) async {
        tester.semantics.tap(
          find.semantics.byPredicate(
            (node) =>
                node.label == label &&
                node.getSemanticsData().hasAction(SemanticsAction.tap),
          ),
        );
        await tester.idle();
      }

      final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

      testWidgets('Keep editing twice in the quit question: the editor stays '
          'and works', (tester) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await askToQuit(tester);
        await say(tester, _keep);
        await say(tester, _keep);
        await tester.pumpAndSettle();
        await expectEditorWorks(tester);
        handle.dispose();
      }, variant: mac);

      testWidgets('Quit without saving twice: only the editor closes', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await askToQuit(tester);
        await say(tester, _quitWithout);
        await say(tester, _quitWithout);
        await tester.pumpAndSettle();
        expectMainWindow(tester);
        expect(steps, ['show window', ..._quitSteps]);
        handle.dispose();
      }, variant: mac);

      testWidgets('Discard twice: only the editor closes', (tester) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await esc(tester);
        await tester.pumpAndSettle();
        await say(tester, 'Discard');
        await say(tester, 'Discard');
        await tester.pumpAndSettle();
        expectMainWindow(tester);
        handle.dispose();
      }, variant: mac);

      testWidgets('Keep editing twice in "Discard changes?": the editor stays '
          'and works', (tester) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await esc(tester);
        await tester.pumpAndSettle();
        await say(tester, _keep);
        await say(tester, _keep);
        await tester.pumpAndSettle();
        await expectEditorWorks(tester);
        handle.dispose();
      }, variant: mac);

      testWidgets('a type twice: it is picked once, and the editor works', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await tester.tap(hook('snippet-editor-type'));
        await tester.pumpAndSettle();
        await say(tester, 'Address');
        await say(tester, 'Address');
        await tester.pumpAndSettle();
        await expectEditorWorks(tester);
        expect(history.snippets.items.single.type, SnippetType.address);
        handle.dispose();
      }, variant: mac);

      testWidgets('a type after a quit has closed the menu: it does not answer '
          'the question', (tester) async {
        final handle = tester.ensureSemantics();
        await startEdit(tester);
        await tester.tap(hook('snippet-editor-type'));
        await tester.pumpAndSettle();
        await quitWithoutFrame(tester);
        await say(tester, 'Address');
        await tester.pumpAndSettle();
        expectOnlyTheQuestion(tester);
        await choose(tester, _keep);
        await expectEditorWorks(tester);
        handle.dispose();
      }, variant: mac);
    });

    for (final (label, choice, saved) in [
      ('Save and quit', QuitChoice.saveAndQuit, edited),
      ('Quit without saving', QuitChoice.quitWithoutSaving, '07700 900123'),
    ]) {
      testWidgets('$label with something else on top closes the editor, not '
          'what is on top', (tester) async {
        await startEdit(tester);
        await askToQuit(tester);
        final question = ModalRoute.of(tester.element(find.text(_title)))!;
        unawaited(
          question.navigator!.push(
            MaterialPageRoute<void>(builder: (_) => const Text('on top')),
          ),
        );
        await tester.pumpAndSettle();
        question.navigator!.removeRoute(question, choice);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('on top'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Semantics && w.properties.identifier == 'snippet-editor',
            skipOffstage: false,
          ),
          findsNothing,
        );
        expect(history.snippets.textOf(id), saved);
        expect(steps, ['show window', ..._quitSteps]);
      });
    }

    testWidgets('the quit question is removed from outside: the editor works', (
      tester,
    ) async {
      await startEdit(tester);
      await askToQuit(tester);
      final question = ModalRoute.of(tester.element(find.text(_title)))!;
      question.navigator!.removeRoute(question);
      await tester.pumpAndSettle();
      await expectEditorWorks(tester);
    });

    testWidgets('the editor is removed from under the quit question: Save and '
        'quit closes nothing else, and does not quit', (tester) async {
      await startEdit(tester);
      await askToQuit(tester);
      final editor = ModalRoute.of(tester.element(hook('snippet-editor')))!;
      await focusButton(tester, _saveAndQuit);
      editor.navigator!.removeRoute(editor);
      await enter(tester);
      await tester.pumpAndSettle();
      expectMainWindow(tester);
      expect(history.snippets.textOf(id), '07700 900123');
      expect(steps, ['show window']);
    });
  });
}
