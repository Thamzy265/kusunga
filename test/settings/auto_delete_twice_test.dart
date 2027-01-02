// M1.15 R1 and L1: the Auto-delete menu pressed twice before the next frame.
// Between the two presses the microtasks run, as they do between two events
// of the real app: by then the first press has closed the menu and opened the
// question. The whole app runs, so a page closed by mistake shows.
import 'dart:ui' show AppLifecycleState, Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:material_ui/material_ui.dart';

import '../support/whole_app.dart';

final menu = find.byKey(const Key('auto-delete-menu'));

/// An option of the open menu.
Finder option(String label) => find.text(label).last;

/// How many menus are open: the button never shows this option here (the
/// setting starts at 30 days).
final openMenus = find.text('Never');
final question = find.byType(AlertDialog);
Finder answer(String label) =>
    find.descendant(of: question, matching: find.text(label));

int? tapNode(WidgetTester tester, Finder finder) {
  int? id;
  void visit(SemanticsNode node) {
    if (id != null) return;
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) {
      id = node.id;
      return;
    }
    node.visitChildren((child) {
      visit(child);
      return id == null;
    });
  }

  visit(tester.getSemantics(finder));
  return id;
}

/// A screen reader's press.
void act(WidgetTester tester, Finder finder) => tester
    .getSemantics(finder)
    .owner!
    .performAction(tapNode(tester, finder)!, SemanticsAction.tap);

const keys = {
  'Enter': LogicalKeyboardKey.enter,
  'Space': LogicalKeyboardKey.space,
};

/// Opens Settings and the menu.
Future<WholeApp> openMenu(WidgetTester tester, {int? daysOld = 10}) async {
  final app = WholeApp(tester);
  await app.show(daysOld: daysOld);
  await app.tab('settings');
  await tester.ensureVisible(menu);
  await tester.pumpAndSettle();
  await tester.tap(menu);
  await tester.pumpAndSettle();
  expect(openMenus, findsOneWidget);
  return app;
}

/// From "After 30 days" up to "After 1 day".
Future<void> focusOneDay(WidgetTester tester) async {
  for (var i = 0; i < 2; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
  }
}

/// One press on an option, then the microtasks, and no frame.
Future<void> pressOption(WidgetTester tester, String label, String how) async {
  switch (how) {
    case 'a screen reader':
      act(tester, option(label));
    case 'a click':
      await tester.tap(option(label), warnIfMissed: false);
    default:
      await tester.sendKeyEvent(keys[how]!);
  }
  await tester.idle();
}

int deletions(WholeApp app) =>
    app.log.codes.where((c) => c == LogCode.historyExpired).length;

void testApp(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(
      name,
      body,
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }),
    );

void main() {
  /// One question, no menu, and each way out of it works.
  Future<void> expectAnswers(
    WidgetTester tester,
    WholeApp app,
    String how,
  ) async {
    expect(question, findsOneWidget);
    expect(find.textContaining('Delete items after 1 day?'), findsOneWidget);
    expect(openMenus, findsNothing);
    expect(app.history.items, hasLength(12));
    if (how == 'Esc') {
      await app.esc();
    } else {
      await tester.tap(answer(how));
      await tester.pump();
      if (how == 'Delete') {
        expect(find.text('12 items deleted'), findsOneWidget);
      }
      await tester.pumpAndSettle();
    }
    app.expectMainPage();
    expect(openMenus, findsNothing);
    final deleted = how == 'Delete';
    expect(app.history.items, hasLength(deleted ? 0 : 12));
    expect(app.history.expiry.days, deleted ? 1 : 30);
    expect(deletions(app), deleted ? 1 : 0);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Auto-delete');
    // Nothing is stuck: the menu opens again.
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(openMenus, findsOneWidget);
    await app.esc();
    app.expectMainPage();
  }

  group('a choice that asks, twice before the next frame', () {
    for (final how in ['a screen reader', 'Enter', 'Space', 'a click']) {
      for (final out in ['Cancel', 'Delete', 'Esc']) {
        testApp('$how: one question, and $out works', (tester) async {
          final app = await openMenu(tester);
          if (keys.containsKey(how)) {
            await focusOneDay(tester);
          }
          await pressOption(tester, 'After 1 day', how);
          await pressOption(tester, 'After 1 day', how);
          await tester.pumpAndSettle();
          await expectAnswers(tester, app, out);
        });
      }
    }

    for (final out in ['Cancel', 'Delete', 'Esc']) {
      testApp('then another option: the first is asked, and $out works', (
        tester,
      ) async {
        final app = await openMenu(tester);
        await pressOption(tester, 'After 1 day', 'a screen reader');
        await pressOption(tester, 'After 7 days', 'a screen reader');
        await tester.pumpAndSettle();
        await expectAnswers(tester, app, out);
      });
    }

    testApp('four times', (tester) async {
      final app = await openMenu(tester);
      for (var i = 0; i < 4; i++) {
        await pressOption(tester, 'After 1 day', 'a screen reader');
      }
      await tester.pumpAndSettle();
      await expectAnswers(tester, app, 'Delete');
    });

    testApp('and once more a frame later, on the closing menu', (tester) async {
      final app = await openMenu(tester);
      final id = tapNode(tester, option('After 1 day'))!;
      final owner = tester.getSemantics(option('After 1 day')).owner!;
      for (var i = 0; i < 2; i++) {
        owner.performAction(id, SemanticsAction.tap);
        await tester.idle();
      }
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        owner.performAction(id, SemanticsAction.tap);
        await tester.idle();
      }
      await tester.pumpAndSettle();
      await expectAnswers(tester, app, 'Cancel');
    });

    testApp('then the menu button: the menu does not open over it', (
      tester,
    ) async {
      final app = await openMenu(tester);
      await pressOption(tester, 'After 1 day', 'a screen reader');
      FocusManager.instance.applyFocusChangesIfNeeded();
      for (final key in keys.values) {
        await tester.sendKeyEvent(key);
        await tester.idle();
      }
      await tester.pumpAndSettle();
      await expectAnswers(tester, app, 'Delete');
    });
  });

  group('a choice with nothing to delete, twice before the next frame', () {
    for (final how in ['a screen reader', 'Enter', 'Space', 'a click']) {
      testApp('$how: saved once, no question', (tester) async {
        final app = await openMenu(tester, daysOld: null);
        if (keys.containsKey(how)) {
          await focusOneDay(tester);
        }
        await pressOption(tester, 'After 1 day', how);
        // Saved at once: it does not wait for a frame.
        expect(app.history.expiry.days, 1);
        await pressOption(tester, 'After 1 day', how);
        await tester.pump();
        expect(question, findsNothing);
        await app.settle();
        app.expectMainPage();
        expect(app.history.expiry.days, 1);
        expect(app.history.items, hasLength(12));
        expect(deletions(app), 0);
      });
    }

    testApp('then another option: the first is kept', (tester) async {
      final app = await openMenu(tester, daysOld: null);
      await pressOption(tester, 'After 7 days', 'a screen reader');
      await pressOption(tester, 'After 1 day', 'a screen reader');
      await tester.pumpAndSettle();
      app.expectMainPage();
      expect(openMenus, findsNothing);
      expect(app.history.expiry.days, 7);
    });
  });

  group('the closed menu, pressed twice before the next frame (L1)', () {
    for (final how in ['a screen reader', 'Enter', 'Space', 'a click']) {
      for (final gap in [false, true]) {
        testApp('$how, ${gap ? 'microtasks' : 'nothing'} between: one menu', (
          tester,
        ) async {
          final app = WholeApp(tester);
          await app.show(daysOld: 10);
          await app.tab('settings');
          await tester.ensureVisible(menu);
          await tester.pumpAndSettle();
          if (keys.containsKey(how)) {
            tester.widget<DropdownButton<int>>(menu).focusNode!.requestFocus();
            await tester.pumpAndSettle();
          }
          for (var i = 0; i < 2; i++) {
            switch (how) {
              case 'a screen reader':
                act(tester, menu);
              case 'a click':
                await tester.tap(menu, warnIfMissed: false);
              default:
                await tester.sendKeyEvent(keys[how]!);
            }
            if (gap) await tester.idle();
          }
          await tester.pumpAndSettle();
          expect(openMenus, findsOneWidget);
          await app.esc();
          expect(openMenus, findsNothing);
          app.expectMainPage();
          expect(app.history.expiry.days, 30);

          // It opens again, and a choice works.
          await tester.tap(menu);
          await tester.pumpAndSettle();
          await tester.tap(option('After 1 day'));
          await tester.pumpAndSettle();
          await expectAnswers(tester, app, 'Delete');
        });
      }
    }

    testApp('a screen reader hears the same button as before', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      await app.tab('settings');
      await tester.ensureVisible(menu);
      await tester.pumpAndSettle();
      final data = tester.getSemantics(menu).getSemanticsData();
      expect(data.identifier, 'settings-auto-delete');
      expect(data.label, 'Auto-delete history\nAfter 30 days');
      expect(data.value, '');
      expect(data.hint, '');
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isExpanded, Tristate.isFalse);
      expect(data.flagsCollection.isFocused, Tristate.isFalse);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.hasAction(SemanticsAction.focus), isTrue);
    });
  });

  group('something else before the next frame', () {
    testApp('the picker: it shows, and the question is there after it', (
      tester,
    ) async {
      final app = await openMenu(tester);
      app.followWindow();
      await pressOption(tester, 'After 1 day', 'a screen reader');
      await pressOption(tester, 'After 1 day', 'a screen reader');
      app.port.press();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      await app.esc();
      await tester.pumpAndSettle();
      await expectAnswers(tester, app, 'Delete');
    });

    testApp('the window hides: the question is there when it shows', (
      tester,
    ) async {
      final app = await openMenu(tester);
      void state(AppLifecycleState s) =>
          tester.binding.handleAppLifecycleStateChanged(s);
      addTearDown(() => state(AppLifecycleState.resumed));
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      await pressOption(tester, 'After 1 day', 'a screen reader');
      await pressOption(tester, 'After 1 day', 'a screen reader');
      // The question is already open, though no frame can draw it yet.
      expect(
        ModalRoute.of(tester.element(menu))!.isCurrent,
        isFalse,
        reason: 'nothing else can open meanwhile',
      );
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await expectAnswers(tester, app, 'Cancel');
    });
  });
}
