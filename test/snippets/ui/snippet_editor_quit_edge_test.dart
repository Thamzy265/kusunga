// M1.14 tester: attempts to break the quit question
// (docs/design/ask-before-quit.md; docs/ui/saved-snippets.md, "Quit dialog").
// The real app, editor, picker controller and quit flow run here; the native
// side is played on the lifecycle channel as TerminationCoordinator does it.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/app.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/history/memory_history_store.dart';
import 'package:kusunga/lifecycle/app_lifecycle.dart';
import 'package:kusunga/lifecycle/quit_flow.dart';
import 'package:kusunga/lifecycle/quit_guard.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/picker_port.dart';
import 'package:kusunga/snippets/memory_snippet_store.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:material_ui/material_ui.dart';

import '../../picker/fake_picker_port.dart';
import '../../support/fakes.dart';

const _title = 'Save changes before you quit?';
const _saveAndQuit = 'Save and quit';
const _quitWithout = 'Quit without saving';
const _keep = 'Keep editing';
const _quitSteps = ['stop tray', 'stop window', 'close history', 'native quit'];
const _secret = 'SECRET-07700';

class _Store extends MemorySnippetStore {
  bool failWrites = false;
  bool capped = false;
  bool unreadable = false;

  @override
  String? contentOf(int id) => unreadable ? null : super.contentOf(id);

  @override
  int insert({
    required String name,
    required String content,
    required SnippetType type,
    required int nowMs,
    String? shortcut,
  }) {
    if (failWrites) throw StateError('disk full $content');
    if (capped) throw SnippetCapReached();
    return super.insert(
      name: name,
      content: content,
      type: type,
      nowMs: nowMs,
      shortcut: shortcut,
    );
  }

  @override
  bool update(
    int id, {
    required String name,
    required String content,
    required SnippetType type,
    required int nowMs,
    String? shortcut,
  }) {
    if (failWrites) throw StateError('disk full $content');
    return super.update(
      id,
      name: name,
      content: content,
      type: type,
      nowMs: nowMs,
      shortcut: shortcut,
    );
  }
}

void main() {
  const channel = MethodChannel('com.wnasoni.kusunga/lifecycle');
  late HistoryService history;
  late FakeClipboardSource source;
  late _Store store;
  late FakeLog log;
  late PickerController picker;
  late FakePickerPort port;
  late QuitFlow quit;
  late List<String> steps;
  late List<String> printed;
  late int id;
  Object? nativeQuitError;

  setUp(() {
    steps = [];
    printed = [];
    nativeQuitError = null;
    store = _Store();
    log = FakeLog();
    source = FakeClipboardSource();
    history = HistoryService(
      store: MemoryHistoryStore(),
      source: source,
      log: log,
      snippetStore: store,
    )..start();
    addTearDown(history.dispose);
    id = history.snippets
        .save(
          name: 'Mobile',
          content: '07700 900123',
          type: SnippetType.phone,
          shortcut: ';mob',
        )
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
  String? focusedButton() {
    final child = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<TextButton>()
        ?.child;
    return child is Text ? child.data : null;
  }

  Future<void> showApp(WidgetTester tester, {bool snippetsTab = true}) async {
    final old = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
    addTearDown(() => debugPrint = old);
    tester.view.physicalSize = const Size(800, 632);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      steps.add('native ${call.method}');
      if (nativeQuitError != null) throw nativeQuitError!;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    port = FakePickerPort();
    picker = PickerController(port: port, log: log, isMac: true);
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
    )..listenForNativeFlush();
    await tester.pumpWidget(
      KusungaApp(
        history: Future.value(history),
        picker: picker,
        quitGuard: guard,
      ),
    );
    await tester.pumpAndSettle();
    if (snippetsTab) {
      await tester.tap(hook('main-tab-snippets'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> openEdit(WidgetTester tester, {String name = 'Mobile'}) async {
    await tester.tap(find.textContaining(name).first);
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
    unawaited(quit.quitFromTray().catchError((Object _) {}));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String button) async {
    await tester.tap(find.widgetWithText(TextButton, button));
    await tester.pumpAndSettle();
  }

  Future<Object?> native(WidgetTester tester, String method) async {
    ByteData? answer;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
      (data) => answer = data,
    );
    await tester.pumpAndSettle();
    return const StandardMethodCodec().decodeEnvelope(answer!);
  }

  /// Cmd+Q and the rest, as TerminationCoordinator does it.
  Future<bool> nativeQuit(WidgetTester tester) async {
    if (await native(tester, 'mayQuit') != false) {
      await native(tester, 'flush');
      return true;
    }
    await native(tester, 'quitStopped');
    return false;
  }

  group('"Save and quit" that is refused never quits and never loses the '
      'text', () {
    Future<void> refused(
      WidgetTester tester, {
      required String message,
      required String content,
      String? name,
      String? shortcut,
      void Function()? before,
    }) async {
      await showApp(tester);
      await openEdit(tester);
      await type(tester, 'content', content);
      if (name != null) await type(tester, 'name', name);
      if (shortcut != null) await type(tester, 'shortcut', shortcut);
      before?.call();
      await askToQuit(tester);
      await choose(tester, _saveAndQuit);
      expect(steps, ['show window']);
      expect(find.text(_title), findsNothing);
      expect(hook('snippet-editor'), findsOneWidget);
      expect(find.textContaining(message), findsOneWidget);
      expect(textIn(tester, 'content'), content);
      if (name != null) expect(textIn(tester, 'name'), name);
      if (shortcut != null) expect(textIn(tester, 'shortcut'), shortcut);

      // It asks again: the edit is still unsaved.
      await askToQuit(tester);
      expect(find.text(_title), findsOneWidget);
    }

    testWidgets('empty content', (tester) async {
      await refused(tester, content: '', message: 'Enter the text to paste.');
    });

    testWidgets('a name that is too long', (tester) async {
      await refused(
        tester,
        content: _secret,
        name: 'n' * 101,
        message: 'Names can be up to 100 characters.',
      );
    });

    testWidgets('a shortcut with a space', (tester) async {
      await refused(
        tester,
        content: _secret,
        shortcut: ';a b',
        message: "Shortcuts can't have spaces or line breaks.",
      );
    });

    testWidgets('a shortcut that another snippet has', (tester) async {
      history.snippets.save(
        name: 'Work',
        content: 'w',
        type: SnippetType.other,
        shortcut: ';work',
      );
      await refused(
        tester,
        content: _secret,
        shortcut: ';work',
        message: 'already uses ;work',
      );
    });

    testWidgets('the database refuses the write; nothing secret is logged', (
      tester,
    ) async {
      await refused(
        tester,
        content: _secret,
        message: "Couldn't save the snippet. Try again.",
        before: () => store.failWrites = true,
      );
      expect(printed.join('\n'), isNot(contains(_secret)));
      expect(history.snippets.textOf(id), '07700 900123');
    });

    testWidgets('editing went off (the list is closed)', (tester) async {
      await refused(
        tester,
        content: _secret,
        message: "Couldn't save the snippet. Try again.",
        before: () => history.snippets.close(),
      );
    });

    testWidgets('the cap is reached, for a new snippet', (tester) async {
      await showApp(tester);
      await tester.tap(hook('snippet-new'));
      await tester.pumpAndSettle();
      await type(tester, 'name', 'Work');
      await type(tester, 'content', _secret);
      store.capped = true;
      await askToQuit(tester);
      await choose(tester, _saveAndQuit);
      expect(steps, ['show window']);
      expect(find.textContaining('1,000 snippets'), findsOneWidget);
      expect(textIn(tester, 'content'), _secret);
    });
  });

  testWidgets('the whole text could not be read: Save and quit does not save '
      'the preview; once readable it saves the whole text', (tester) async {
    final long = 'long ${'x' * 5000} end';
    history.snippets.save(
      id: id,
      name: 'Mobile',
      content: long,
      type: SnippetType.phone,
      shortcut: ';mob',
    );
    await showApp(tester);
    expect(history.snippets.items.single.preview, isNot(long));
    store.unreadable = true;
    await openEdit(tester);
    await type(tester, 'name', 'Renamed');
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window']);
    expect(find.text("Couldn't open the snippet. Try again."), findsOneWidget);
    expect(textIn(tester, 'name'), 'Renamed');

    store.unreadable = false;
    expect(history.snippets.textOf(id), long);
    await askToQuit(tester);
    await choose(tester, _saveAndQuit);
    expect(steps, ['show window', 'show window', ..._quitSteps]);
    expect(history.snippets.textOf(id), long);
    expect(history.snippets.items.single.name, 'Renamed');
  });

  testWidgets('each field counts as an edit on its own, and putting it back '
      'does not', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'shortcut', ';new');
    expect(await native(tester, 'mayQuit'), isFalse);
    await type(tester, 'shortcut', ';mob');
    expect(await native(tester, 'mayQuit'), isTrue);

    await type(tester, 'name', 'Mobile ');
    expect(await native(tester, 'mayQuit'), isFalse);
    await type(tester, 'name', 'Mobile');
    expect(await native(tester, 'mayQuit'), isTrue);

    await tester.tap(hook('snippet-editor-type'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Address').last);
    await tester.pumpAndSettle();
    expect(await native(tester, 'mayQuit'), isFalse);
  });

  testWidgets('a new snippet with nothing typed quits without a question', (
    tester,
  ) async {
    await showApp(tester);
    await tester.tap(hook('snippet-new'));
    await tester.pumpAndSettle();
    await askToQuit(tester);
    expect(find.text(_title), findsNothing);
    expect(steps, _quitSteps);
  });

  testWidgets('"Save as snippet" from history: an edit is asked about, and '
      'quitting without saving adds no snippet', (tester) async {
    await showApp(tester, snippetsTab: false);
    source.copy('from history');
    await tester.pumpAndSettle();
    final itemId = history.items.single.id;
    await tester.tap(hook('history-save-snippet-$itemId'));
    await tester.pumpAndSettle();
    await type(tester, 'name', 'Renamed');
    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
    await choose(tester, _quitWithout);
    expect(steps, ['show window', ..._quitSteps]);
    expect(history.snippets.items.map((s) => s.name), ['Mobile']);
  });

  testWidgets('keyboard: Tab goes through the three buttons and round, and '
      'Enter presses the focused one', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    await askToQuit(tester);
    final seen = [focusedButton()];
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      seen.add(focusedButton());
    }
    expect(seen, [_keep, _saveAndQuit, _quitWithout, _keep]);

    // Enter on the default button keeps editing.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(textIn(tester, 'content'), _secret);
    expect(steps, ['show window']);

    // Tab once from there, Enter: Save and quit.
    await askToQuit(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(steps, ['show window', 'show window', ..._quitSteps]);
    expect(history.snippets.textOf(id), _secret);
  });

  testWidgets('the question says nothing from the snippet to a screen reader', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    await type(tester, 'name', '$_secret-name');
    await askToQuit(tester);
    final said = <String>[];
    void walk(SemanticsNode node) {
      final d = node.getSemanticsData();
      said.addAll([d.label, d.value, d.hint, d.tooltip, d.identifier]);
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    var root = tester.getSemantics(find.text(_title));
    while (root.parent != null) {
      root = root.parent!;
    }
    walk(root);
    expect(said, contains(_title));
    expect(said.join('\n'), isNot(contains(_secret)));
    handle.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Cancel then open again at once: the closing editor does not '
      'remove the new one from the guard', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await tester.tap(hook('snippet-editor-cancel'));
    await tester.pump(const Duration(milliseconds: 10));
    // The first editor is still on its way out.
    await tester.tap(find.textContaining('Mobile').first, warnIfMissed: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    if (hook('snippet-editor').evaluate().isEmpty) await openEdit(tester);
    await type(tester, 'content', _secret);
    await askToQuit(tester);
    expect(find.text(_title), findsOneWidget);
    expect(steps, ['show window']);
  });

  testWidgets('an editor removed from outside is forgotten: the next quit '
      'goes on with no question', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(hook('snippet-editor'), findsNothing);
    await askToQuit(tester);
    expect(steps, _quitSteps);
    expect(printed, isEmpty);
  });

  testWidgets('a double click on "Quit without saving" quits once and pops '
      'nothing else', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    await askToQuit(tester);
    final button = find.widgetWithText(TextButton, _quitWithout);
    await tester.tap(button);
    await tester.pump();
    await tester.tap(button, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(steps, ['show window', ..._quitSteps]);
    expect(hook('main-tab-snippets'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('native could not quit after "Quit without saving": the saved '
      'snippet is unchanged and the next quit tries again with no question', (
    tester,
  ) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    nativeQuitError = PlatformException(code: _secret);
    await askToQuit(tester);
    await choose(tester, _quitWithout);
    expect(history.snippets.textOf(id), '07700 900123');
    expect(printed.join('\n'), isNot(contains(_secret)));

    nativeQuitError = null;
    steps.clear();
    await askToQuit(tester);
    expect(find.text(_title), findsNothing);
    // The history was closed once already; only the rest runs again.
    expect(steps, ['stop tray', 'stop window', 'native quit']);
  });

  testWidgets('after a cancelled Cmd+Q, history, the picker and the next quit '
      'work, and the history is closed exactly once', (tester) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    expect(await nativeQuit(tester), isFalse);
    await choose(tester, _keep);

    source.copy('copied after the cancelled quit');
    await tester.pump();
    expect(history.items.single.preview, 'copied after the cancelled quit');
    port.press();
    await tester.pumpAndSettle();
    expect(picker.mode, WindowMode.picker);
    await picker.closePicker();
    await tester.pumpAndSettle();
    expect(textIn(tester, 'content'), _secret);

    await tester.tap(hook('snippet-editor-save'));
    await tester.pumpAndSettle();
    steps.clear();
    expect(await nativeQuit(tester), isTrue);
    expect(steps, ['close history']);
  });

  testWidgets('a toast is up: it is put away and the question shows', (
    tester,
  ) async {
    await showApp(tester);
    await openEdit(tester);
    await type(tester, 'content', _secret);
    picker.showCopiedToast();
    await tester.pumpAndSettle();
    expect(picker.mode, WindowMode.toast);
    await askToQuit(tester);
    expect(picker.mode, WindowMode.manage);
    expect(port.calls, contains('hideToast'));
    expect(find.text(_title), findsOneWidget);
    expect(focusedButton(), _keep);
    await tester.pump(picker.toastDuration);
    expect(find.text(_title), findsOneWidget);
  });

  for (final (label, outcome) in [
    ('pasted', PasteOutcome.pasted),
    ('could only copy', PasteOutcome.targetGone),
  ]) {
    testWidgets('a quit while a picker paste is running ($label): nothing is '
        'torn down, and the question can be reached and answered after it', (
      tester,
    ) async {
      await showApp(tester);
      await openEdit(tester);
      await type(tester, 'content', _secret);
      port.press();
      await tester.pumpAndSettle();
      port
        ..pasteGate = Completer<void>()
        ..pasteAnswer = outcome;
      unawaited(picker.pasteSnippet(id));
      await tester.pump();
      expect(await nativeQuit(tester), isFalse);
      expect(steps, ['show window']);
      port.pasteGate!.complete();
      await tester.pumpAndSettle();

      expect(await nativeQuit(tester), isFalse);
      expect(picker.mode, WindowMode.manage);
      expect(find.text(_title), findsOneWidget);
      await choose(tester, _keep);
      expect(textIn(tester, 'content'), _secret);
      expect(steps.toSet(), {'show window'});
      await tester.pump(picker.toastDuration);
    });
  }

  // Finding M1.14-T1: the key that opens an editor, pressed twice before the
  // next frame, stacked two; the quit guard then lost the lower one.
  group('one editor at a time', () {
    testWidgets('F2 twice in one frame opens one editor, and a quit asks about '
        'its edit with the text intact', (tester) async {
      await showApp(tester);
      await tester.tap(find.textContaining('Mobile').first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsOneWidget);
      await type(tester, 'content', _secret);
      await askToQuit(tester);
      expect(steps, ['show window']);
      expect(find.text(_title), findsOneWidget);
      expect(textIn(tester, 'content'), _secret);
    });

    testWidgets('F2 and New snippet in one frame open one editor: the first', (
      tester,
    ) async {
      await showApp(tester);
      await tester.tap(find.textContaining('Mobile').first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.tap(hook('snippet-new'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsOneWidget);
      expect(textIn(tester, 'name'), 'Mobile');
    });

    testWidgets('S twice on a History row opens one editor; saving it adds one '
        'snippet, says so once and gives the row its focus back', (
      tester,
    ) async {
      await showApp(tester, snippetsTab: false);
      source.copy('from history');
      await tester.pumpAndSettle();
      await tester.tap(find.text('from history'));
      await tester.pump();
      final row = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsOneWidget);
      await type(tester, 'name', 'Renamed');
      await askToQuit(tester);
      expect(find.text(_title), findsOneWidget);
      await choose(tester, _keep);
      expect(textIn(tester, 'name'), 'Renamed');

      await tester.tap(hook('snippet-editor-save'));
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsNothing);
      expect(history.snippets.items.map((s) => s.name), ['Mobile', 'Renamed']);
      expect(find.text('Snippet saved'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, row);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Snippet saved'), findsNothing);
    });

    testWidgets('F2 twice, then Save: the row is selected and "Snippet saved" '
        'shows once', (tester) async {
      await showApp(tester);
      await tester.tap(find.textContaining('Mobile').first);
      await tester.pump();
      final row = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
      await type(tester, 'content', _secret);
      await tester.tap(hook('snippet-editor-save'));
      await tester.pumpAndSettle();
      expect(hook('snippet-editor'), findsNothing);
      expect(history.snippets.textOf(id), _secret);
      expect(FocusManager.instance.primaryFocus, row);
      expect(find.text('Snippet saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Snippet saved'), findsNothing);
    });

    for (final (how, close) in <(String, Future<void> Function(WidgetTester))>[
      ('Cancel', (tester) => tester.tap(hook('snippet-editor-cancel'))),
      ('Save', (tester) => tester.tap(hook('snippet-editor-save'))),
      (
        'removal from outside',
        (tester) async {
          final route = ModalRoute.of(tester.element(hook('snippet-editor')))!;
          route.navigator!.removeRoute(route);
        },
      ),
      (
        'the whole app being rebuilt',
        (tester) async {
          await tester.pumpWidget(const SizedBox());
          await showApp(tester);
        },
      ),
    ]) {
      testWidgets('after $how the editor opens again, and a quit asks about '
          'it', (tester) async {
        await showApp(tester);
        await openEdit(tester);
        await close(tester);
        await tester.pumpAndSettle();
        expect(hook('snippet-editor'), findsNothing);
        await openEdit(tester);
        await type(tester, 'content', _secret);
        await askToQuit(tester);
        expect(find.text(_title), findsOneWidget);
      });
    }
  });
}
