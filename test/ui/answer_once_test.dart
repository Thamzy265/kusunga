// M1.15 (c): two presses in one frame on any button of a dialog, or on a
// button that opens one, act once and close only that dialog
// (docs/design/keyboard-and-dialog-faults.md, P1). The whole app runs, so a
// second pop shows as a missing main page.
import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/settings/ui/your_data_section.dart';
import 'package:kusunga/shortcuts/typed_shortcuts_port.dart';
import 'package:material_ui/material_ui.dart';

import '../support/whole_app.dart';

Finder inDialog(String label) => find.descendant(
  of: find.byType(Dialog),
  matching: find.ancestor(
    of: find.text(label),
    matching: find.bySubtype<ButtonStyleButton>(),
  ),
);

/// The keyboard: Enter on the button.
void enterOn(WidgetTester tester, Finder button) {
  final text = find.descendant(of: button, matching: find.byType(Text));
  Focus.of(tester.element(text.first)).requestFocus();
}

/// A screen reader's press. It needs no focus and no pointer, so nothing in
/// Flutter stops a second one before the next frame (a second click is
/// stopped by the navigator).
void act(WidgetTester tester, Finder button) {
  SemanticsNode? target;
  void visit(SemanticsNode node) {
    if (target != null) return;
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) {
      target = node;
      return;
    }
    node.visitChildren((child) {
      visit(child);
      return target == null;
    });
  }

  visit(tester.getSemantics(button));
  target!.owner!.performAction(target!.id, SemanticsAction.tap);
}

typedef Case = ({
  String name,
  Future<void> Function(WholeApp app) open,
  Finder Function(WholeApp app) button,
  void Function(WholeApp app) check,
});

/// Every test here runs as on a Mac.
void testApp(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, body, variant: onMac);

void main() {
  final cases = <Case>[
    (
      name: 'Clear all history?, Cancel',
      open: (a) => a.openClearHistory(),
      button: (_) => inDialog('Cancel'),
      check: (a) => expect(a.history.items, hasLength(12)),
    ),
    (
      name: 'Clear all history?, Clear history',
      open: (a) => a.openClearHistory(),
      button: (_) => inDialog('Clear history'),
      check: (a) => expect(a.history.items, isEmpty),
    ),
    (
      name: 'Keep, Cancel',
      open: (a) => a.openKeep(),
      button: (_) => inDialog('Cancel'),
      check: (a) => expect(a.history.limit, 200),
    ),
    (
      name: 'Keep, Delete',
      open: (a) => a.openKeep(),
      button: (_) => inDialog('Delete 2 items'),
      check: (a) {
        expect(a.history.limit, 10);
        expect(a.history.items, hasLength(10));
      },
    ),
    (
      name: 'Auto-delete, Cancel',
      open: (a) => a.openAutoDelete(),
      button: (_) => inDialog('Cancel'),
      check: (a) => expect(a.history.items, hasLength(12)),
    ),
    (
      name: 'Auto-delete, Delete',
      open: (a) => a.openAutoDelete(),
      button: (_) => inDialog('Delete'),
      check: (a) => expect(a.history.items, isEmpty),
    ),
    (
      name: 'Export, Cancel',
      open: (a) => a.openExport(),
      button: (a) => a.hook('export-cancel'),
      check: (a) => expect(a.files.saves, 0),
    ),
    (
      name: 'Export, Save',
      open: (a) async {
        a.files.savePath = '${a.dir.path}/out.json';
        await a.openExport();
      },
      button: (a) => a.hook('export-save'),
      check: (a) {
        expect(a.files.saves, 1);
        expect(find.text(exportedMessage(1, null)), findsOneWidget);
      },
    ),
    (
      name: 'Import, Cancel',
      open: (a) => a.openImport(),
      button: (a) => a.hook('import-cancel'),
      check: (a) => expect(a.history.snippets.items, hasLength(1)),
    ),
    (
      name: 'Import, Import',
      open: (a) => a.openImport(),
      button: (a) => a.hook('import-confirm'),
      check: (a) {
        expect(a.history.snippets.items, hasLength(2));
        // A second import would find everything there already.
        expect(
          find.text('Imported 1 snippet and 1 history item.'),
          findsOneWidget,
        );
      },
    ),
    (
      name: 'Delete everything, Cancel',
      open: (a) => a.openDeleteEverything(),
      button: (a) => a.hook('delete-everything-cancel'),
      check: (a) => expect(a.history.items, hasLength(12)),
    ),
    (
      name: 'Delete everything, OK when done',
      open: (a) async {
        await a.openDeleteEverything();
        await a.press('delete-everything-confirm');
        await a.settle();
      },
      button: (a) => a.hook('delete-everything-ok'),
      check: (a) => expect(a.quits, 1),
    ),
    (
      name: 'Typed shortcuts card, Not now',
      open: (a) => a.openTypedCard(),
      button: (a) => a.hook('typed-shortcuts-card-not-now'),
      check: (a) => expect(a.settings['typed_shortcuts_on'], '0'),
    ),
    (
      name: 'Typed shortcuts card, Continue',
      open: (a) => a.openTypedCard(),
      button: (a) => a.hook('typed-shortcuts-card-continue'),
      check: (a) => expect(
        a.typed.calls.where((c) => c == 'requestListenAccess'),
        hasLength(1),
      ),
    ),
    (
      name: 'Choose an app, a row',
      open: (a) => a.openChooseApp(),
      button: (a) => a.hook('add-app-row-com.example.notes'),
      check: (a) => expect(
        a.history.ignoredApps.list().where(
          (i) => i.appId == 'com.example.notes',
        ),
        hasLength(1),
      ),
    ),
  ];

  for (final c in cases) {
    for (final how in ['a screen reader', 'Enter']) {
      // A row of the app list is not a button: Enter is in its own test below.
      if (how == 'Enter' && c.name.startsWith('Choose')) continue;
      testApp('${c.name}: two presses with $how in one frame act once', (
        tester,
      ) async {
        final app = WholeApp(tester);
        await app.show(daysOld: c.name.startsWith('Auto') ? 3 : null);
        await c.open(app);
        final button = c.button(app);
        expect(button, findsOneWidget);
        if (how == 'Enter') {
          enterOn(tester, button);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          act(tester, button);
          act(tester, button);
        }
        await app.settle();
        app.expectMainPage();
        c.check(app);
      });
    }
  }

  for (final (name, open) in <(String, Future<void> Function(WholeApp))>[
    ('Clear all history?', (a) => a.openClearHistory()),
    ('Keep', (a) => a.openKeep()),
    ('Export', (a) => a.openExport()),
    ('Import', (a) => a.openImport()),
    ('Delete everything', (a) => a.openDeleteEverything()),
    ('Typed shortcuts card', (a) => a.openTypedCard()),
    ('Choose an app', (a) => a.openChooseApp()),
    ('Licences', (a) => a.openLicences()),
  ]) {
    testApp('$name: Esc twice in one frame closes only it', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      await open(app);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await app.settle();
      app.expectMainPage();
    });
  }

  testApp('Cancel, then the confirm button in the same frame: cancelled', (
    tester,
  ) async {
    final app = WholeApp(tester);
    await app.show();
    app.files.savePath = '${app.dir.path}/out.json';
    await app.openExport();
    act(tester, app.hook('export-cancel'));
    act(tester, app.hook('export-save'));
    await app.settle();
    app.expectMainPage();
    expect(app.files.saves, 0);

    await app.openImport();
    act(tester, app.hook('import-cancel'));
    act(tester, app.hook('import-confirm'));
    await app.settle();
    app.expectMainPage();
    expect(app.history.snippets.items, hasLength(1));

    await app.openDeleteEverything();
    act(tester, app.hook('delete-everything-cancel'));
    act(tester, app.hook('delete-everything-confirm'));
    await app.settle();
    app.expectMainPage();
    expect(app.history.items, hasLength(12));
  });

  for (final other in ['Cancel', 'Esc']) {
    testApp('Delete everything, then $other in the same frame: it runs, '
        'says so and quits', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      await app.openDeleteEverything();
      await tester.tap(app.hook('delete-everything-confirm'));
      if (other == 'Esc') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        act(tester, app.hook('delete-everything-cancel'));
      }
      await app.settle();
      expect(app.hook('delete-everything-ok'), findsOneWidget);
      await tester.tap(app.hook('delete-everything-ok'));
      await app.settle();
      expect(app.quits, 1);
    });
  }

  testApp('Choose an app: Enter twice in one frame adds one app', (
    tester,
  ) async {
    final app = WholeApp(tester);
    await app.show();
    await app.openChooseApp();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await app.settle();
    app.expectMainPage();
    expect(
      app.history.ignoredApps.list().where(
        (i) => i.appId.startsWith('com.example'),
      ),
      hasLength(1),
    );
  });

  group(
    'a button that opens a dialog, pressed twice in one frame, opens one',
    () {
      for (final (name, tab, id) in [
        ('Export', 'settings', 'your-data-export'),
        ('Import', 'settings', 'your-data-import'),
        ('Delete all history', 'settings', 'your-data-delete-history'),
        ('Delete everything', 'settings', 'your-data-delete-everything'),
        ('View licences', 'settings', 'about-view-licences'),
        ('Typed shortcuts', 'snippets', 'typed-shortcuts-switch'),
        ('Add app', 'privacy', 'typed-shortcuts-add-app'),
        ('New snippet', 'snippets', 'snippet-new'),
      ]) {
        testApp(name, (tester) async {
          final app = WholeApp(tester);
          await app.show();
          app.prepareImport();
          app.typed.onStatus = TypedShortcutStatus.needsPermission;
          await app.tab(tab);
          await tester.ensureVisible(app.hook(id));
          await tester.pumpAndSettle();
          act(tester, app.hook(id));
          act(tester, app.hook(id));
          await app.settle();
          final open = [
            ...find.byType(Dialog).evaluate(),
            ...find.byType(LicensePage).evaluate(),
          ];
          expect(open, hasLength(1));
          if (id == 'your-data-import') expect(app.files.opens, 1);
          await app.esc();
          app.expectMainPage();
        });
      }

      testApp('Clear history in the menu: one dialog, and the page stays', (
        tester,
      ) async {
        final app = WholeApp(tester);
        await app.show();
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        act(tester, find.text('Clear history'));
        act(tester, find.text('Clear history'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await app.esc();
        app.expectMainPage();
        expect(app.history.items, hasLength(12));
      });

      for (final menu in ['history', 'snippets']) {
        testApp('the $menu menu button: one menu', (tester) async {
          final app = WholeApp(tester);
          await app.show();
          if (menu == 'snippets') {
            tester.view.physicalSize = const Size(500, 632);
            await app.tab('snippets');
          }
          final button = menu == 'history'
              ? find.byTooltip('More options')
              : app.hook('snippet-more-${app.snippet}');
          act(tester, button);
          act(tester, button);
          await tester.pumpAndSettle();
          expect(
            find.text(menu == 'history' ? 'Clear history' : 'Copy'),
            findsOneWidget,
          );
          await app.esc();
          app.expectMainPage();
          expect(find.bySubtype<PopupMenuItem<Object?>>(), findsNothing);
        });
      }

      testApp('a choice in a snippet row menu: the page stays', (tester) async {
        final app = WholeApp(tester);
        await app.show();
        tester.view.physicalSize = const Size(500, 632);
        await app.tab('snippets');
        await app.press('snippet-more-${app.snippet}');
        await tester.pumpAndSettle();
        act(tester, find.text('Copy').last);
        act(tester, find.text('Copy').last);
        await tester.pumpAndSettle();
        app.expectMainPage();
      });

      testApp('a choice in the Auto-delete menu: the page stays', (
        tester,
      ) async {
        final app = WholeApp(tester);
        await app.show(daysOld: 3);
        await app.tab('settings');
        final menu = find.byKey(const Key('auto-delete-menu'));
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        act(tester, find.text('After 1 day').last);
        act(tester, find.text('After 1 day').last);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await app.esc();
        app.expectMainPage();
      });
    },
  );

  group(
    'work that ends while something else is on top closes its own dialog',
    () {
      testApp('Export', (tester) async {
        final app = WholeApp(tester);
        await app.show();
        final saveAs = app.files.holdSave();
        await app.openExport();
        final context = tester.element(app.hook('export-save'));
        await tester.tap(app.hook('export-save'));
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('on top')),
          ),
        );
        await tester.pump();
        saveAs.complete('${app.dir.path}/out.json');
        await app.settle();
        expect(find.text('on top'), findsOneWidget);
        expect(app.hook('export-save'), findsNothing);
        expect(app.files.saves, 1);
        await app.esc();
        app.expectMainPage();
      });

      testApp('Import', (tester) async {
        final app = WholeApp(tester);
        await app.show();
        await app.openImport();
        final context = tester.element(app.hook('import-confirm'));
        await tester.tap(app.hook('import-confirm'));
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('on top')),
          ),
        );
        await app.settle();
        expect(find.text('on top'), findsOneWidget);
        expect(app.hook('import-confirm'), findsNothing);
        expect(app.history.snippets.items, hasLength(2));
        await app.esc();
        app.expectMainPage();
      });
    },
  );
}
