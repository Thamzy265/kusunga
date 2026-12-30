// M1.15 (b): the picker and the toast show whatever is open in the main
// window, and what was open comes back as it was (docs/ui/history-picker.md,
// "With something open in the main window"). The window changes size as native
// code does it: after Dart has switched, before the next frame.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/picker_port.dart';
import 'package:kusunga/picker/ui/picker_panel.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/whole_app.dart';

String get _toast => defaultTargetPlatform == TargetPlatform.macOS
    ? 'Copied — press ⌘V to paste.'
    : 'Copied — press Ctrl+V to paste.';
const _quitTitle = 'Save changes before you quit?';

void testApp(
  String name,
  Future<void> Function(WidgetTester) body, {
  Set<TargetPlatform> on = const {TargetPlatform.macOS},
}) => testWidgets(name, body, variant: TargetPlatformVariant(on));

const _both = {TargetPlatform.macOS, TargetPlatform.windows};

final _search = find.descendant(
  of: find.byType(PickerPanel),
  matching: find.byType(TextField),
);

FocusNode? get _focus => FocusManager.instance.primaryFocus;

bool _searchHasFocus(WidgetTester tester) =>
    tester.widget<TextField>(_search).focusNode!.hasPrimaryFocus;

typedef Open = ({
  String name,
  int? daysOld,
  Future<void> Function(WholeApp) open,
  Finder Function(WholeApp) shows,
});

final _open = <Open>[
  (
    name: 'the snippet editor',
    daysOld: null,
    open: (a) => a.openEditor(),
    shows: (a) => a.hook('snippet-editor'),
  ),
  (
    name: 'the type menu',
    daysOld: null,
    open: (a) async {
      await a.openEditor();
      await a.press('snippet-editor-type');
      await a.tester.pumpAndSettle();
    },
    shows: (_) =>
        find.byWidgetPredicate((w) => w is PopupMenuItem<SnippetType>),
  ),
  (
    name: 'Discard changes?',
    daysOld: null,
    open: (a) async {
      await a.openEditor();
      await a.esc();
    },
    shows: (_) => find.text('Discard changes?'),
  ),
  (
    name: 'Clear all history?',
    daysOld: null,
    open: (a) => a.openClearHistory(),
    shows: (_) => find.text('Clear all history?'),
  ),
  (
    name: 'the Keep question',
    daysOld: null,
    open: (a) => a.openKeep(),
    shows: (_) => find.textContaining('Keep only the newest 10 items?'),
  ),
  (
    name: 'the Auto-delete question',
    daysOld: 3,
    open: (a) => a.openAutoDelete(),
    shows: (_) => find.textContaining('Delete items after 1 day?'),
  ),
  (
    name: 'Export',
    daysOld: null,
    open: (a) => a.openExport(),
    shows: (_) => find.text('Export your data'),
  ),
  (
    name: 'Import',
    daysOld: null,
    open: (a) => a.openImport(),
    shows: (a) => a.hook('import-confirm'),
  ),
  (
    name: 'Delete everything',
    daysOld: null,
    open: (a) => a.openDeleteEverything(),
    shows: (a) => a.hook('delete-everything-confirm'),
  ),
  (
    name: 'the typed shortcuts card',
    daysOld: null,
    open: (a) => a.openTypedCard(),
    shows: (a) => a.hook('typed-shortcuts-card'),
  ),
  (
    name: 'Choose an app',
    daysOld: null,
    open: (a) => a.openChooseApp(),
    shows: (a) => a.hook('choose-app-dialog'),
  ),
  (
    name: 'the licences page',
    daysOld: null,
    open: (a) => a.openLicences(),
    shows: (_) => find.byType(LicensePage),
  ),
];

void main() {
  Future<WholeApp> start(WidgetTester tester, {int? daysOld}) async {
    final app = WholeApp(tester);
    await app.show(daysOld: daysOld);
    app.followWindow();
    return app;
  }

  for (final o in _open) {
    // The typed shortcuts card is a Mac thing.
    final on = o.name == 'the typed shortcuts card'
        ? const {TargetPlatform.macOS}
        : _both;
    group('with ${o.name} open', () {
      testApp('the shortcut shows the picker from the first frame, search and '
          'Esc work, and it comes back with its focus', (tester) async {
        final app = await start(tester, daysOld: o.daysOld);
        await o.open(app);
        expect(o.shows(app), findsAtLeast(1));
        final before = _focus;

        app.port.press();
        await tester.pump();
        expect(o.shows(app), findsNothing, reason: 'the first frame');
        expect(_search, findsOneWidget);
        await tester.pumpAndSettle();
        expect(o.shows(app), findsNothing);
        expect(_searchHasFocus(tester), isTrue);

        await tester.enterText(_search, 'item 7');
        await tester.pumpAndSettle();
        expect(find.text('1 match'), findsOneWidget);

        await app.esc();
        expect(app.port.calls.where((c) => c == 'close'), hasLength(1));
        expect(find.byType(PickerPanel), findsNothing);
        expect(o.shows(app), findsAtLeast(1));
        expect(_focus, same(before));
      }, on: on);

      testApp('a paste works and the toast shows, then it comes back', (
        tester,
      ) async {
        final app = await start(tester, daysOld: o.daysOld);
        await o.open(app);
        final before = _focus;
        app.port.pasteAnswer = PasteOutcome.focusTimeout;
        await app.openPicker();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(app.port.pastes.single.text, 'item 12');
        expect(find.text(_toast), findsOneWidget);
        expect(o.shows(app), findsNothing);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.text(_toast), findsNothing);
        expect(o.shows(app), findsAtLeast(1));
        expect(_focus, same(before));
      }, on: on);
    });
  }

  group('the open edit', () {
    testApp('keeps its text, selection and scroll position', (tester) async {
      final app = await start(tester);
      tester.view.physicalSize = WholeApp.size;
      await app.openEditor(
        content: [for (var i = 1; i <= 40; i++) 'line $i'].join('\n'),
      );
      app.text('content').selection = const TextSelection(
        baseOffset: 2,
        extentOffset: 12,
      );
      await tester.pumpAndSettle();
      // Scrolled away from the selection.
      final scroll = tester
          .state<ScrollableState>(
            find.descendant(
              of: app.field('content'),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      final at = scroll.pixels;
      expect(at, greaterThan(100));

      await app.openPicker();
      await app.esc();
      expect(app.node('content').hasPrimaryFocus, isTrue);
      expect(app.text('content').text, startsWith('line 1\nline 2'));
      expect(
        app.text('content').selection,
        const TextSelection(baseOffset: 2, extentOffset: 12),
      );
      expect(scroll.pixels, at);
    });

    testApp('keeps the caret in a one-line field, which selects all its text '
        'when it gets the focus', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      app.node('name').requestFocus();
      await tester.pumpAndSettle();
      app.text('name').selection = const TextSelection.collapsed(offset: 3);
      await tester.pumpAndSettle();
      await app.openPicker();
      await app.esc();
      expect(app.node('name').hasPrimaryFocus, isTrue);
      expect(
        app.text('name').selection,
        const TextSelection.collapsed(offset: 3),
      );
      // Typing goes on there.
      tester.testTextInput.enterText('Mob!ile');
      await tester.pump();
      expect(app.text('name').text, 'Mob!ile');
    });

    testApp('is never laid out at the small size, so it stays a sheet', (
      tester,
    ) async {
      final app = await start(tester);
      await app.openEditor();
      final sheet = tester.element(
        find.byKey(const ValueKey('snippet-editor-sheet')),
      );
      await app.openPicker();
      expect(sheet.mounted, isTrue);
      expect((sheet.renderObject! as RenderBox).size.width, 480);
      await app.esc();
      expect(sheet.mounted, isTrue);
    });
  });

  testApp('not one pixel of the open edit is drawn in the small window, from '
      'the first frame on', (tester) async {
    // The "DEBUG" banner is above everything in a test.
    WidgetsApp.debugAllowBannerOverride = false;
    addTearDown(() => WidgetsApp.debugAllowBannerOverride = true);

    Future<ByteData> shot() async {
      final view = tester.binding.renderViews.single;
      // ignore: invalid_use_of_protected_member
      final layer = view.layer! as OffsetLayer;
      return (await tester.runAsync(() async {
        final image = await layer.toImage(Offset.zero & WholeApp.pickerSize);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        return bytes!;
      }))!;
    }

    Future<List<ByteData>> open(WholeApp app) async {
      app.port.press();
      await tester.pump();
      final first = await shot();
      await tester.pump(const Duration(milliseconds: 50));
      final second = await shot();
      await tester.pumpAndSettle();
      final frames = [first, second, await shot()];
      await app.esc();
      return frames;
    }

    final app = await start(tester);
    // The same picker with nothing open but the page.
    await app.tab('snippets');
    final without = await open(app);
    await app.openEditor();
    final withEdit = await open(app);
    expect(app.hook('snippet-editor'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      expect(
        listEquals(
          withEdit[i].buffer.asUint8List(),
          without[i].buffer.asUint8List(),
        ),
        isTrue,
        reason: 'frame ${i + 1}',
      );
    }
    // The page itself is not in the first frame either: it is empty but for
    // the picker, which starts to fade in.
    final first = withEdit.first.buffer.asUint32List();
    expect(first.toSet(), hasLength(1));
  });

  testApp('a screen reader reads the picker only', (tester) async {
    final app = await start(tester);
    await app.openEditor();
    bool read(String label) =>
        find.semantics.byLabel(RegExp(label)).evaluate().isNotEmpty;
    expect(read('Edit snippet'), isTrue);
    await app.openPicker();
    expect(read('Kusunga picker'), isTrue);
    for (final label in ['Edit snippet', 'Content', 'Save', 'Privacy']) {
      expect(read(label), isFalse, reason: label);
    }
    await app.esc();
    expect(read('Edit snippet'), isTrue);
    expect(read('Kusunga picker'), isFalse);
  });

  testApp('what is hidden cannot take the focus', (tester) async {
    final app = await start(tester);
    await app.openEditor();
    final content = app.node('content');
    await app.openPicker();
    content.requestFocus();
    await tester.pumpAndSettle();
    expect(content.hasFocus, isFalse);
    expect(_searchHasFocus(tester), isTrue);
    // Nor with the Tab key.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_searchHasFocus(tester), isTrue);
    await app.esc();
    expect(content.hasPrimaryFocus, isTrue);
  });

  testApp('the picker keys work with a dialog open: arrows, Control+Tab and '
      'Cmd+number', (tester) async {
    final app = await start(tester);
    await app.openExport();
    await app.openPicker();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(app.port.pastes.last.text, 'item 10');

    await app.openPicker();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(app.port.pastes.last.text, 'item 9');

    await app.openPicker();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(app.port.pastes, hasLength(3));
    expect(app.port.pastes.last.text, '07700 900123');
    expect(find.text('Export your data'), findsOneWidget);
    _expectButtonFocused('Cancel');
  });

  testApp('the right-click menu of the search field shows and works', (
    tester,
  ) async {
    final app = await start(tester);
    await app.openEditor();
    await app.openPicker();
    await tester.enterText(_search, 'item 7');
    await tester.pumpAndSettle();
    await tester.tap(
      _search,
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_search).controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 6),
    );
  }, on: const {TargetPlatform.windows});

  group('a dialog that changes while it is hidden', () {
    for (final (name, daysOld, open)
        in <(String, int?, Future<void> Function(WholeApp))>[
          ('Clear all history?', null, (a) => a.openClearHistory()),
          ('Auto-delete', 3, (a) => a.openAutoDelete()),
        ]) {
      testApp('$name closes itself behind the picker; the picker stays and the '
          'page comes back', (tester) async {
        final app = await start(tester, daysOld: daysOld);
        await open(app);
        await app.openPicker();
        app.history.clear();
        await tester.pumpAndSettle();
        expect(find.byType(PickerPanel), findsOneWidget);
        expect(_searchHasFocus(tester), isTrue);
        await app.esc();
        app.expectMainPage();
        // The keyboard is on the page: Tab works.
        expect(_focus!.ancestors, isNotEmpty);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(_focus!.context, isNotNull);
        expect(_focus, isNot(isA<FocusScopeNode>()));
      });
    }

    testApp('Import opens behind the picker when its file has been checked, '
        'and then starts on Cancel', (tester) async {
      final app = await start(tester);
      app.prepareImport();
      await app.tab('settings');
      final pick = app.files.holdOpen();
      await app.press('your-data-import');
      await tester.pumpAndSettle();
      await app.openPicker();
      pick.complete(app.files.openPath);
      await app.settle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(_searchHasFocus(tester), isTrue);
      await app.esc();
      expect(app.hook('import-confirm'), findsOneWidget);
      _expectButtonFocused('Cancel');
    });
  });

  group('a quit', () {
    testApp('with an unsaved edit puts the picker away and asks', (
      tester,
    ) async {
      final app = await start(tester);
      await app.openEditor();
      await app.openPicker();
      final done = app.quit.quitFromTray();
      await tester.pumpAndSettle();
      expect(find.byType(PickerPanel), findsNothing);
      expect(find.text(_quitTitle), findsOneWidget);
      _expectButtonFocused('Keep editing');
      expect(app.quitSteps, ['show window']);
      await app.esc();
      await done;
      expect(app.quitSteps, ['show window']);
      expect(app.node('content').hasPrimaryFocus, isTrue);
      expect(app.text('content').text, '07700 900999');
    });

    testApp('with a question open over the edit puts the picker away and '
        'keeps the question', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await app.esc();
      await app.openPicker();
      await app.quit.quitFromTray();
      await tester.pumpAndSettle();
      expect(find.byType(PickerPanel), findsNothing);
      expect(find.text('Discard changes?'), findsOneWidget);
      expect(find.text(_quitTitle), findsNothing);
      _expectButtonFocused('Keep editing');
      expect(app.quitSteps, ['show window']);
    });
  });

  group('in one frame', () {
    /// The picker is there and has the keyboard; the main window is hidden.
    void expectPicker(WidgetTester tester, WholeApp app) {
      expect(find.byType(PickerPanel), findsOneWidget);
      expect(_searchHasFocus(tester), isTrue);
      expect(app.hook('main-tab-history'), findsNothing);
      expect(tester.takeException(), isNull);
    }

    testApp('the shortcut, then Esc: Esc does not reach the edit', (
      tester,
    ) async {
      final app = await start(tester);
      await app.openEditor();
      app.port.press();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?', skipOffstage: false), findsNothing);
      if (find.byType(PickerPanel).evaluate().isNotEmpty) await app.esc();
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(find.text('Discard changes?'), findsNothing);
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });

    testApp('the shortcut, then Cmd+Enter: the edit is not saved', (
      tester,
    ) async {
      final app = await start(tester);
      await app.openEditor();
      app.port.press();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      expect(app.history.snippets.textOf(app.snippet), '07700 900123');
      await app.esc();
      expect(app.hook('snippet-editor'), findsOneWidget);
    });

    testApp('Esc on the edit, then the shortcut: the picker shows over the '
        'question, which then starts on Keep editing', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      app.port.press();
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      await app.esc();
      expect(find.text('Discard changes?'), findsOneWidget);
      _expectButtonFocused('Keep editing');
      await app.esc();
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });

    testApp('Esc on an unchanged editor, then the shortcut: it has closed '
        'behind the picker', (tester) async {
      final app = await start(tester);
      await app.openEditor(content: null);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      app.port.press();
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      await app.esc();
      app.expectMainPage();
      expect(_focus!.context, isNotNull);
    });

    for (final (name, id) in [
      ('Save', 'snippet-editor-save'),
      ('Cancel', 'snippet-editor-cancel'),
    ]) {
      testApp('$name, then the shortcut', (tester) async {
        final app = await start(tester);
        await app.openEditor();
        await tester.tap(app.hook(id));
        app.port.press();
        await tester.pumpAndSettle();
        expectPicker(tester, app);
        await app.esc();
        if (name == 'Save') {
          app.expectMainPage();
          expect(app.history.snippets.textOf(app.snippet), '07700 900999');
        } else {
          expect(find.text('Discard changes?'), findsOneWidget);
          _expectButtonFocused('Keep editing');
        }
      });

      testApp('the shortcut, then $name', (tester) async {
        final app = await start(tester);
        await app.openEditor();
        app.port.press();
        await tester.tap(app.hook(id), warnIfMissed: false);
        await tester.pumpAndSettle();
        expectPicker(tester, app);
        await app.esc();
        // Pressed or not, the text is not lost and one thing shows.
        final saved =
            app.history.snippets.textOf(app.snippet) == '07700 900999';
        expect(
          app.hook('snippet-editor'),
          saved ? findsNothing : findsOneWidget,
        );
        if (!saved) expect(app.text('content').text, '07700 900999');
      });
    }

    testApp('the type menu opens, then the shortcut', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await tester.tap(app.hook('snippet-editor-type'));
      app.port.press();
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      await app.esc();
      expect(find.text('Address'), findsOneWidget);
      await tester.tap(find.text('Address'));
      await tester.pumpAndSettle();
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(find.text('Address'), findsOneWidget);
    });

    testApp('the shortcut twice: one picker', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      app.port
        ..press()
        ..press();
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      await app.esc();
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });

    testApp('Esc twice in the picker closes only the picker', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await app.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(find.text('Discard changes?'), findsNothing);
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });

    testApp('Esc in the picker, then the shortcut: a new, empty picker, and '
        'the edit gets its focus back after it', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await app.openPicker();
      await tester.enterText(_search, 'item 7');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      app.port.press();
      await tester.pumpAndSettle();
      expectPicker(tester, app);
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      await app.esc();
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });

    testApp('Enter twice in the picker pastes once', (tester) async {
      final app = await start(tester);
      await app.openEditor();
      await app.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(app.port.pastes, hasLength(1));
      expect(app.hook('snippet-editor'), findsOneWidget);
      expect(app.node('content').hasPrimaryFocus, isTrue);
    });
  });

  for (final (name, wait) in [
    ('in the same frame as', 0),
    ('during the animation of', 40),
  ]) {
    testApp('the shortcut $name a dialog opening: it is open behind the '
        'picker, and starts on Cancel', (tester) async {
      final app = await start(tester);
      await app.tab('settings');
      await app.press('your-data-export');
      if (wait > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: wait));
      }
      app.port.press();
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpAndSettle();
      expect(_searchHasFocus(tester), isTrue);
      await app.esc();
      expect(find.text('Export your data'), findsOneWidget);
      _expectButtonFocused('Cancel');
    });

    testApp('the shortcut $name a dialog closing: it is gone after the '
        'picker, and the focus is on the page', (tester) async {
      final app = await start(tester);
      await app.openExport();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // Cancel
      if (wait > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: wait));
      }
      app.port.press();
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpAndSettle();
      expect(_searchHasFocus(tester), isTrue);
      await app.esc();
      app.expectMainPage();
      expect(_focus!.context, isNotNull);
    });
  }

  testApp('the shortcut in the same frame as the licences page opening: Esc '
      'closes the picker, then the page', (tester) async {
    final app = await start(tester);
    await app.tab('settings');
    await app.press('about-view-licences');
    app.port.press();
    await app.settle();
    expect(_searchHasFocus(tester), isTrue);
    await app.esc();
    expect(find.byType(LicensePage), findsOneWidget);
    await app.settle();
    await app.esc();
    app.expectMainPage();
  });

  testApp('with nothing focused on the page, nothing is focused after the '
      'picker', (tester) async {
    final app = await start(tester);
    _focus!.unfocus();
    await tester.pumpAndSettle();
    final before = _focus;
    expect(before, isA<FocusScopeNode>());
    await app.openPicker();
    await app.esc();
    expect(_focus, same(before));
  });

  testApp('the toast while a dialog is open, then the shortcut, then Esc', (
    tester,
  ) async {
    final app = await start(tester);
    await app.openExport();
    final before = _focus;
    app.picker.showCopiedToast();
    await tester.pump();
    expect(find.text(_toast), findsOneWidget);
    expect(find.text('Export your data'), findsNothing);
    app.port.press();
    await tester.pump();
    expect(find.text(_toast), findsNothing);
    expect(find.text('Export your data'), findsNothing);
    await tester.pumpAndSettle();
    expect(_searchHasFocus(tester), isTrue);
    await app.esc();
    expect(find.text('Export your data'), findsOneWidget);
    expect(_focus, same(before));
    expect(app.picker.mode, WindowMode.manage);
  });
}

void _expectButtonFocused(String label) {
  final button = _focus?.context
      ?.findAncestorWidgetOfExactType<TextButton>()
      ?.child;
  expect(button, isA<Text>());
  expect((button! as Text).data, label);
}
