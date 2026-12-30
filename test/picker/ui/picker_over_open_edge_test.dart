// M1.15 (b), edges: more things open, every paste outcome, work that ends
// while the main window is hidden, the focus when its owner has gone, quits
// from more states, and buttons that must still work the next time.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/app.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/picker_port.dart';
import 'package:kusunga/picker/ui/picker_panel.dart';
import 'package:kusunga/settings/ui/your_data_section.dart';
import 'package:kusunga/shortcuts/typed_shortcuts_port.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/whole_app.dart';

final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);
const _both = TargetPlatformVariant({
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

final _search = find.descendant(
  of: find.byType(PickerPanel),
  matching: find.byType(TextField),
);
FocusNode? get _focus => FocusManager.instance.primaryFocus;
bool _searchHasFocus(WidgetTester tester) =>
    tester.widget<TextField>(_search).focusNode!.hasPrimaryFocus;

String get _paste =>
    defaultTargetPlatform == TargetPlatform.macOS ? '⌘V' : 'Ctrl+V';

Future<WholeApp> _start(
  WidgetTester tester, {
  int items = 12,
  int? daysOld,
}) async {
  final app = WholeApp(tester);
  await app.show(items: items, daysOld: daysOld);
  app.followWindow();
  return app;
}

/// The focus is on something that is there and can be left with Tab.
Future<void> _expectKeyboardWorks(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pumpAndSettle();
  expect(_focus, isNotNull);
  expect(_focus!.context?.mounted, isTrue);
  expect(_focus, isNot(isA<FocusScopeNode>()));
}

Future<void> _cmd(WidgetTester tester, LogicalKeyboardKey key) async {
  final modifier = defaultTargetPlatform == TargetPlatform.macOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

void main() {
  group('the picker does the same with a dialog open', () {
    testWidgets(
      'Home, End, Page Up, Page Down, Control+Shift+Tab and a click',
      (tester) async {
        final app = await _start(tester, items: 40);
        Future<List<String>> run() async {
          final got = <String>[];
          Future<void> pick(List<LogicalKeyboardKey> keys) async {
            await app.openPicker();
            for (final k in keys) {
              await tester.sendKeyEvent(k);
            }
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pumpAndSettle();
            got.add(app.port.pastes.last.text);
          }

          await pick([LogicalKeyboardKey.end]);
          await pick([LogicalKeyboardKey.end, LogicalKeyboardKey.home]);
          await pick([LogicalKeyboardKey.pageDown]);
          await pick([LogicalKeyboardKey.end, LogicalKeyboardKey.pageUp]);
          await app.openPicker();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          got.add(app.port.pastes.last.text);
          await app.openPicker();
          await tester.tap(find.textContaining('item 38'));
          await tester.pumpAndSettle();
          got.add(app.port.pastes.last.text);
          return got;
        }

        await app.tab('history');
        final without = await run();
        await app.openExport();
        final withDialog = await run();
        expect(withDialog, without);
        expect(without.first, 'item 1');
        expect(without[4], '07700 900123', reason: 'the snippet');
        expect(find.text('Export your data'), findsOneWidget);
      },
      variant: _both,
    );

    for (final outcome in PasteOutcome.values) {
      testWidgets('paste outcome ${outcome.name}: the same message, then the '
          'edit and its focus', (tester) async {
        final app = await _start(tester);
        await app.openEditor();
        app.port.pasteAnswer = outcome;
        await app.openPicker();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        final mac = defaultTargetPlatform == TargetPlatform.macOS;
        final expected = switch (outcome) {
          PasteOutcome.pasted || PasteOutcome.pastedForced => null,
          PasteOutcome.failed => "Couldn't copy. Try again.",
          PasteOutcome.noPermission when mac =>
            'Copied — press ⌘V to paste. Allow pasting in Kusunga to do this '
                'for you.',
          PasteOutcome.targetElevated when !mac =>
            "Copied — press Ctrl+V to paste. Kusunga can't paste into apps "
                'run as administrator.',
          _ => 'Copied — press $_paste to paste.',
        };
        expect(app.picker.toastText, expected);
        if (expected != null) {
          expect(find.text(expected), findsOneWidget);
          expect(app.hook('snippet-editor'), findsNothing);
          await tester.pump(const Duration(seconds: 5));
        }
        await tester.pumpAndSettle();
        expect(app.picker.mode, WindowMode.manage);
        expect(app.hook('snippet-editor'), findsOneWidget);
        expect(app.node('content').hasPrimaryFocus, isTrue);
        expect(app.text('content').text, '07700 900999');
      }, variant: _both);
    }
  });

  group('more things that can be open', () {
    for (final (name, open, shows)
        in <
          (String, Future<void> Function(WholeApp), Finder Function(WholeApp))
        >[
          (
            'the History "More options" menu',
            (a) async {
              await a.tester.tap(find.byTooltip('More options'));
              await a.tester.pumpAndSettle();
            },
            (_) => find.text('Clear history'),
          ),
          (
            'a snippet row menu',
            (a) async {
              a.tester.view.physicalSize = const Size(500, 632);
              await a.tab('snippets');
              await a.press('snippet-more-${a.snippet}');
              await a.tester.pumpAndSettle();
            },
            (_) => find.text('Delete'),
          ),
          (
            'the Auto-delete list',
            (a) async {
              await a.tab('settings');
              final menu = find.byKey(const Key('auto-delete-menu'));
              await a.tester.ensureVisible(menu);
              await a.tester.pumpAndSettle();
              await a.tester.tap(menu);
              await a.tester.pumpAndSettle();
            },
            (_) => find.text('After 1 day'),
          ),
        ]) {
      testWidgets('$name: hidden while the picker shows, still open after', (
        tester,
      ) async {
        final app = await _start(tester);
        await open(app);
        final size = tester.view.physicalSize;
        expect(shows(app), findsAtLeast(1));
        final before = _focus;
        app.port.press();
        await tester.pump();
        expect(shows(app), findsNothing);
        await tester.pumpAndSettle();
        expect(_searchHasFocus(tester), isTrue);
        await app.esc();
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(shows(app), findsAtLeast(1));
        expect(_focus, same(before));
        await app.esc();
        app.expectMainPage();
        expect(app.history.items, hasLength(12));
      }, variant: _both);
    }

    testWidgets('a pending Undo: Cmd/Ctrl+Z in the picker does not undo, and '
        'it still does afterwards', (tester) async {
      final app = await _start(tester);
      await tester.tap(find.textContaining('item 12'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(app.history.items, hasLength(11));
      await app.openPicker();
      expect(find.text('Undo'), findsNothing);
      await _cmd(tester, LogicalKeyboardKey.keyZ);
      expect(app.history.items, hasLength(11));
      await app.esc();
      expect(find.text('Undo'), findsOneWidget);
      await _cmd(tester, LogicalKeyboardKey.keyZ);
      expect(app.history.items, hasLength(12));
    }, variant: _both);
  });

  group('nothing hidden can be reached', () {
    testWidgets('under the toast: no click, key or text input reaches the '
        'edit', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      final save = tester.getCenter(app.hook('snippet-editor-save'));
      final cancel = tester.getCenter(app.hook('snippet-editor-cancel'));
      app.picker.showCopiedToast();
      await tester.pump();
      for (final at in [save, cancel, const Offset(5, 5)]) {
        await tester.tapAt(at);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await _cmdNoSettle(tester, LogicalKeyboardKey.enter);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(app.history.snippets.textOf(app.snippet), '07700 900123');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(find.text('Discard changes?'), findsNothing);
      expect(app.node('content').hasPrimaryFocus, isTrue);
      expect(app.text('content').text, '07700 900999');
    }, variant: _both);

    testWidgets('under the toast: Enter does not answer a question', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openClearHistory();
      app.picker.showCopiedToast();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Clear all history?'), findsOneWidget);
      expect(app.history.items, hasLength(12));
    }, variant: _both);

    testWidgets('what is typed in the picker goes to its search only', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openEditor();
      final content = app.text('content');
      await app.openPicker();
      tester.testTextInput.enterText('item 3');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_search).controller!.text, 'item 3');
      expect(content.text, '07700 900999');
      await app.esc();
      tester.testTextInput.enterText('typed after');
      await tester.pump();
      expect(app.text('content').text, 'typed after');
    }, variant: _both);
  });

  testWidgets('a screen reader reads the toast only, not the edit', (
    tester,
  ) async {
    final app = await _start(tester);
    await app.openEditor();
    bool read(String label) =>
        find.semantics.byLabel(RegExp(label)).evaluate().isNotEmpty;
    app.picker.showCopiedToast();
    await tester.pump();
    expect(read('Copied'), isTrue);
    for (final label in ['Edit snippet', 'Content', 'Save', 'Privacy']) {
      expect(read(label), isFalse, reason: label);
    }
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(read('Edit snippet'), isTrue);
  }, variant: _both);

  group('work that ends while the main window is hidden', () {
    testWidgets('Export saved: the picker stays; after it the Export button '
        'works again', (tester) async {
      final app = await _start(tester);
      final saveAs = app.files.holdSave();
      app.files.savePath = '${app.dir.path}/second.json';
      await app.openExport();
      await tester.tap(app.hook('export-save'));
      await tester.pump();
      app.port.press();
      await tester.pump(const Duration(milliseconds: 300));
      saveAs.complete('${app.dir.path}/first.json');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(exportedMessage(1, null)), findsNothing);
      expect(find.byType(PickerPanel), findsOneWidget);
      expect(_searchHasFocus(tester), isTrue);
      await app.esc();
      app.expectMainPage();
      await _expectKeyboardWorks(tester);
      await app.press('your-data-export');
      await tester.pumpAndSettle();
      await tester.tap(app.hook('export-save'));
      await app.settle();
      app.expectMainPage();
      expect(app.files.saves, 2);
    }, variant: _both);

    testWidgets('Export failed: the error is there after the picker, and Save '
        'can be pressed again', (tester) async {
      final app = await _start(tester);
      final saveAs = app.files.holdSave();
      app.files.savePath = '${app.dir.path}/good.json';
      await app.openExport();
      await tester.tap(app.hook('export-save'));
      await tester.pump();
      app.port.press();
      await tester.pump(const Duration(milliseconds: 300));
      // A folder that does not exist.
      saveAs.complete('${app.dir.path}/missing/out.json');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await app.esc();
      expect(app.hook('export-save'), findsOneWidget);
      await tester.tap(app.hook('export-save'));
      await app.settle();
      app.expectMainPage();
      expect(app.files.saves, 2);
      expect(find.text(exportedMessage(1, null)), findsOneWidget);
    }, variant: _both);

    testWidgets('the history arrives while the picker shows: the picker fills, '
        'and the page is usable after', (tester) async {
      final app = await _start(tester);
      final opening = Completer<HistoryService>();
      final picker = PickerController(
        port: app.port,
        log: app.log,
        isMac: defaultTargetPlatform == TargetPlatform.macOS,
      );
      addTearDown(picker.dispose);
      await picker.start();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        KusungaApp(history: opening.future, picker: picker),
      );
      await tester.pump(const Duration(milliseconds: 400));
      app.port.press();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PickerPanel), findsOneWidget);
      await picker.attach(app.history);
      opening.complete(app.history);
      await tester.pumpAndSettle();
      expect(find.textContaining('item 12'), findsOneWidget);
      expect(_searchHasFocus(tester), isTrue);
      await app.esc();
      app.expectMainPage();
      await _expectKeyboardWorks(tester);
    }, variant: _both);
  });

  group('the window changes while hidden', () {
    testWidgets('dark mode and 200% text are on the page after the picker', (
      tester,
    ) async {
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final app = await _start(tester);
      await app.openEditor();
      await app.openPicker();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byType(PickerPanel))).brightness,
        Brightness.dark,
      );
      expect(tester.takeException(), isNull);
      await app.esc();
      final editor = tester.element(app.hook('snippet-editor'));
      expect(Theme.of(editor).brightness, Brightness.dark);
      expect(MediaQuery.textScalerOf(editor).scale(10), 20);
      expect(app.node('content').hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);
    }, variant: _both);

    testWidgets('the window comes back at another size: the page is laid out '
        'for it', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      await app.openPicker();
      await app.esc();
      tester.view.physicalSize = const Size(400, 632);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(app.hook('snippet-editor')).width,
        lessThanOrEqualTo(400),
      );
      expect(tester.takeException(), isNull);
    }, variant: _both);

    testWidgets('the app is taken down with the picker open: no error', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openEditor();
      await app.openPicker();
      await tester.pumpWidget(const SizedBox());
      app.port.press();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    }, variant: _mac);
  });

  group('modes in quick succession', () {
    testWidgets('picker, toast, picker, Open Kusunga: the edit and its focus', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openEditor();
      app.port.pasteAnswer = PasteOutcome.focusTimeout;
      await app.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      app.port.press();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await app.picker.prepareManageWindow();
      await tester.pumpAndSettle();
      expect(app.node('content').hasPrimaryFocus, isTrue);
      expect(app.text('content').text, '07700 900999');
      await tester.pump(const Duration(seconds: 5));
      expect(app.picker.mode, WindowMode.manage);
    }, variant: _both);

    testWidgets('the shortcut in the frame after Esc, before the focus is '
        'back', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      app.node('name').requestFocus();
      await tester.pumpAndSettle();
      const caret = TextSelection.collapsed(offset: 3);
      app.text('name').selection = caret;
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await app.openPicker();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.idle();
        app.port.press();
        await tester.pumpAndSettle();
        expect(_searchHasFocus(tester), isTrue);
        await app.esc();
      }
      expect(app.node('name').hasPrimaryFocus, isTrue);
      expect(app.text('name').selection, caret);
    }, variant: _both);
  });

  group('a quit from', () {
    Future<void> expectAsked(WidgetTester tester, WholeApp app) async {
      expect(find.byType(PickerPanel), findsNothing);
      expect(find.text('Save changes before you quit?'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // Keep editing
      await tester.pumpAndSettle();
      expect(find.text('Save changes before you quit?'), findsNothing);
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(app.text('content').text, '07700 900999');
      expect(app.quitSteps, isNot(contains('stop window')));
    }

    testWidgets('the picker over the type menu', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      await app.press('snippet-editor-type');
      await tester.pumpAndSettle();
      await app.openPicker();
      unawaited(app.quit.quitFromTray());
      await tester.pumpAndSettle();
      await expectAsked(tester, app);
    }, variant: _both);

    testWidgets('the toast over the edit', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      app.picker.showCopiedToast();
      await tester.pump();
      unawaited(app.quit.quitFromTray());
      await tester.pumpAndSettle();
      expect(app.port.calls, contains('hideToast'));
      await expectAsked(tester, app);
      await tester.pump(const Duration(seconds: 5));
    }, variant: _both);

    testWidgets('the picker over the quit question: one question, on Keep '
        'editing', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      unawaited(app.quit.quitFromTray());
      await tester.pumpAndSettle();
      await app.openPicker();
      expect(find.text('Save changes before you quit?'), findsNothing);
      await app.quit.quitFromTray();
      await tester.pumpAndSettle();
      await expectAsked(tester, app);
    }, variant: _both);

    testWidgets('the picker, where Save and quit is refused: the edit stays '
        'and the picker works again', (tester) async {
      final app = await _start(tester);
      await app.openEditor();
      await tester.enterText(app.field('name'), '');
      await tester.pump();
      await app.openPicker();
      final done = app.quit.quitFromTray();
      await tester.pumpAndSettle();
      await tester.tap(app.hook('quit-dialog-save'));
      await tester.pumpAndSettle();
      await done;
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(app.node('name').hasPrimaryFocus, isTrue);
      expect(app.quitSteps, isNot(contains('stop window')));
      await app.openPicker();
      await app.esc();
      expect(app.node('name').hasPrimaryFocus, isTrue);
    }, variant: _both);
  });

  group('two different buttons in one frame', () {
    for (final (name, first, second) in [
      ('Export, then Import', 'your-data-export', 'your-data-import'),
      (
        'Delete everything, then Import',
        'your-data-delete-everything',
        'your-data-import',
      ),
    ]) {
      testWidgets('$name: one dialog, no file panel', (tester) async {
        final app = await _start(tester);
        app.prepareImport();
        await app.tab('settings');
        await tester.ensureVisible(app.hook(first));
        await tester.pumpAndSettle();
        final a = tester.widget<ButtonStyleButton>(_button(app, first));
        final b = tester.widget<ButtonStyleButton>(_button(app, second));
        a.onPressed!();
        b.onPressed!();
        await app.settle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(app.files.opens, 0);
        await app.esc();
        app.expectMainPage();
      }, variant: _mac);
    }

    testWidgets('Import pressed twice on its dialog imports once', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openImport();
      final run = tester
          .widget<ButtonStyleButton>(_button(app, 'import-confirm'))
          .onPressed!;
      run();
      run();
      await app.settle();
      app.expectMainPage();
      expect(
        app.log.codes.where((c) => c == LogCode.dataImported),
        hasLength(1),
      );
    }, variant: _mac);

    testWidgets('Delete everything pressed twice on its dialog deletes once', (
      tester,
    ) async {
      final app = await _start(tester);
      await app.openDeleteEverything();
      final run = tester
          .widget<ButtonStyleButton>(_button(app, 'delete-everything-confirm'))
          .onPressed!;
      run();
      run();
      await app.settle();
      expect(
        app.log.codes.where((c) => c == LogCode.deleteEverythingDone),
        hasLength(1),
      );
    }, variant: _mac);
  });

  group('a button works again after its dialog has gone', () {
    for (final (name, open) in <(String, Future<void> Function(WholeApp))>[
      ('Clear all history?', (a) => a.openClearHistory()),
      ('Keep', (a) => a.openKeep()),
      ('Auto-delete', (a) => a.openAutoDelete()),
      ('Export', (a) => a.openExport()),
      ('Import', (a) => a.openImport()),
      ('Delete everything', (a) => a.openDeleteEverything()),
      ('the typed shortcuts card', (a) => a.openTypedCard()),
      ('Choose an app', (a) => a.openChooseApp()),
      ('licences', (a) => a.openLicences()),
    ]) {
      testWidgets('$name, three times', (tester) async {
        final app = await _start(
          tester,
          daysOld: name == 'Auto-delete' ? 3 : null,
        );
        for (var i = 0; i < 3; i++) {
          await open(app);
          expect(
            find.byType(Dialog).evaluate().length +
                find.byType(LicensePage).evaluate().length,
            1,
            reason: 'time ${i + 1}',
          );
          await app.esc();
          await app.settle();
          app.expectMainPage();
        }
      }, variant: _mac);
    }

    testWidgets('Export and Import after a cancelled file panel', (
      tester,
    ) async {
      final app = await _start(tester);
      app.files.savePath = null;
      await app.openExport();
      await tester.tap(app.hook('export-save'));
      await app.settle();
      expect(app.hook('export-save'), findsOneWidget);
      await tester.tap(app.hook('export-save'));
      await app.settle();
      expect(app.files.saves, 2);
      await app.esc();

      app.files.openPath = null;
      await app.press('your-data-import');
      await app.settle();
      await app.press('your-data-import');
      await app.settle();
      expect(app.files.opens, 2);
      app.expectMainPage();
    }, variant: _mac);

    testWidgets('the typed shortcuts switch after Not now', (tester) async {
      final app = await _start(tester);
      app.typed.onStatus = TypedShortcutStatus.needsPermission;
      await app.tab('snippets');
      for (var i = 0; i < 2; i++) {
        await app.press('typed-shortcuts-switch');
        await tester.pumpAndSettle();
        await tester.tap(app.hook('typed-shortcuts-card-not-now'));
        await tester.pumpAndSettle();
        app.expectMainPage();
      }
      await app.press('typed-shortcuts-switch');
      await tester.pumpAndSettle();
      expect(app.hook('typed-shortcuts-card'), findsOneWidget);
    }, variant: _mac);
  });
}

Finder _button(WholeApp app, String id) => find.descendant(
  of: app.hook(id),
  matching: find.bySubtype<ButtonStyleButton>(),
);

Future<void> _cmdNoSettle(WidgetTester tester, LogicalKeyboardKey key) async {
  final modifier = defaultTargetPlatform == TargetPlatform.macOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pump();
}
