// Tester probes for 802062d (M1.15 R1, L1): no history entry is left behind,
// only Delete deletes, and the menu button never goes dead.
import 'dart:async';
import 'dart:io';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/history/memory_history_store.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/settings/ui/settings_screen.dart';
import 'package:kusunga/theme/tokens.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';
import '../support/whole_app.dart';

final menu = find.byKey(const Key('auto-delete-menu'));

/// The open menus themselves: the button's own text can be any option.
final openMenus = find.byWidgetPredicate(
  (w) => '${w.runtimeType}'.startsWith('_DropdownMenu<'),
);
final question = find.byType(AlertDialog);
Finder option(String label) => find.text(label).last;
Finder answer(String label) =>
    find.descendant(of: question, matching: find.text(label));

/// The first node at or under [finder] with a tap action.
SemanticsNode tapNode(WidgetTester tester, Finder finder) {
  SemanticsNode? found;
  void visit(SemanticsNode node) {
    if (found != null) return;
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) {
      found = node;
      return;
    }
    node.visitChildren((child) {
      visit(child);
      return found == null;
    });
  }

  visit(tester.getSemantics(finder));
  return found!;
}

void act(WidgetTester tester, Finder finder) => tester
    .getSemantics(finder)
    .owner!
    .performAction(tapNode(tester, finder).id, SemanticsAction.tap);

/// Two screen-reader presses with the microtasks between, and no frame.
Future<void> twice(WidgetTester tester, String first, [String? second]) async {
  act(tester, option(first));
  await tester.idle();
  act(tester, option(second ?? first));
  await tester.idle();
  await tester.pumpAndSettle();
}

Future<void> openByClick(WidgetTester tester) async {
  await tester.ensureVisible(menu);
  await tester.pumpAndSettle();
  await tester.tap(menu);
  await tester.pumpAndSettle();
  expect(openMenus, findsOneWidget);
}

FocusNode menuNode(WidgetTester tester) =>
    tester.widget<DropdownButton<int>>(menu).focusNode!;

Future<void> focusMenu(WidgetTester tester) async {
  await tester.ensureVisible(menu);
  menuNode(tester).requestFocus();
  await tester.pumpAndSettle();
  expect(menuNode(tester).hasPrimaryFocus, isTrue);
}

/// No empty entry is left on the page, and nothing is left to go back to:
/// the next Esc or Back is not swallowed.
void expectCleanPage(WidgetTester tester) {
  final route = ModalRoute.of(tester.element(menu))!;
  expect(route.isCurrent, isTrue, reason: 'the page is on top');
  expect(route.willHandlePopInternally, isFalse, reason: 'leftover entry');
  expect(Navigator.of(tester.element(menu)).canPop(), isFalse);
}

const openKeys = {
  'Enter': LogicalKeyboardKey.enter,
  'numpad Enter': LogicalKeyboardKey.numpadEnter,
  'Space': LogicalKeyboardKey.space,
};

/// The test key simulation has no numpad Enter code for Windows.
String? platformFor(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.numpadEnter ? 'macos' : null;

extension on WidgetTester {
  Future<void> hit(LogicalKeyboardKey key) =>
      sendKeyEvent(key, platform: platformFor(key));
}

int deletions(WholeApp app) =>
    app.log.codes.where((c) => c == LogCode.historyExpired).length;

Future<WholeApp> settingsTab(WidgetTester tester, {int? daysOld = 10}) async {
  final app = WholeApp(tester);
  await app.show(daysOld: daysOld);
  await app.tab('settings');
  await tester.ensureVisible(menu);
  await tester.pumpAndSettle();
  return app;
}

void testApp(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(
      name,
      body,
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }),
    );

class _Store extends FlakyStore {
  _Store(super.inner);
  bool failCount = false;

  @override
  int countOlderThan(int cutoffMs, {int? notBefore}) {
    if (failCount) throw const FileSystemException('read failed');
    return super.countOlderThan(cutoffMs, notBefore: notBefore);
  }
}

void main() {
  group('no history entry is left behind', () {
    testApp('many times in a row: each double press, each way out', (
      tester,
    ) async {
      final app = await settingsTab(tester);
      final outs = <Future<void> Function()>[
        () async {
          await tester.tap(answer('Cancel'));
          await tester.pumpAndSettle();
        },
        app.esc,
        () async {
          // Outside the question.
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
        },
        () async {
          // The system's Back.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        },
      ];
      for (var round = 0; round < 3; round++) {
        for (final out in outs) {
          await openByClick(tester);
          await twice(tester, 'After 1 day');
          expect(question, findsOneWidget);
          await out(); // once
          expect(question, findsNothing);
          app.expectMainPage();
          expectCleanPage(tester);
        }
      }
      expect(app.history.items, hasLength(12));
      expect(app.history.expiry.days, 30);
      expect(deletions(app), 0);
    });

    testApp('one press only, then each answer', (tester) async {
      final app = await settingsTab(tester);
      for (final out in ['Cancel', 'Delete']) {
        await openByClick(tester);
        act(tester, option('After 1 day'));
        await tester.pumpAndSettle();
        expect(ModalRoute.of(tester.element(question))!.isCurrent, isTrue);
        expect(
          ModalRoute.of(tester.element(question))!.willHandlePopInternally,
          isFalse,
        );
        await tester.tap(answer(out));
        await tester.pumpAndSettle();
        app.expectMainPage();
        expectCleanPage(tester);
      }
      expect(app.history.expiry.days, 1);
      expect(deletions(app), 1);
    });

    testApp('nothing to delete, again and again, the earlier question gone', (
      tester,
    ) async {
      final app = await settingsTab(tester);
      // A question first, so that one is on record.
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      await app.esc();
      app.history.clear();
      await tester.pumpAndSettle();
      for (final days in ['After 1 day', 'After 7 days', 'Never']) {
        await openByClick(tester);
        await twice(tester, days);
        expect(question, findsNothing);
        expect(openMenus, findsNothing);
        app.expectMainPage();
        expectCleanPage(tester);
      }
      expect(app.history.expiry.days, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      app.expectMainPage();
    });

    // With nothing to delete the choice is saved at once and the focus is
    // back on the button before the next frame, so the second key is an
    // ordinary press on it: at most one menu, and one Esc closes it.
    for (final MapEntry(key: how, value: key) in openKeys.entries) {
      for (final wait in ['nothing', 'microtasks']) {
        testApp('nothing to delete, $how twice with $wait between: saved '
            'once, at most one menu', (tester) async {
          final app = await settingsTab(tester, daysOld: null);
          await openByClick(tester);
          for (var i = 0; i < 2; i++) {
            await tester.hit(LogicalKeyboardKey.arrowUp);
            await tester.pumpAndSettle();
          }
          for (var i = 0; i < 2; i++) {
            await tester.hit(key);
            if (wait == 'microtasks') await tester.idle();
          }
          await tester.pumpAndSettle();
          expect(app.history.expiry.days, 1);
          expect(question, findsNothing);
          expect(openMenus.evaluate().length, lessThanOrEqualTo(1));
          if (openMenus.evaluate().isNotEmpty) await app.esc();
          expect(openMenus, findsNothing);
          app.expectMainPage();
          expectCleanPage(tester);
          expect(app.history.expiry.days, 1);
          expect(menuNode(tester).hasPrimaryFocus, isTrue);
        });
      }
    }
  });

  group('only Delete deletes', () {
    for (final (name, value) in <(String, Object?)>[
      ('nothing', null),
      ('the text "true"', 'true'),
      ('the number 1', 1),
      ('an object', Object()),
      ('a list of true', [true]),
    ]) {
      testApp('the question closed with $name keeps everything', (
        tester,
      ) async {
        final app = await settingsTab(tester);
        await openByClick(tester);
        await twice(tester, 'After 1 day');
        Navigator.of(tester.element(question)).pop(value);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        app.expectMainPage();
        expectCleanPage(tester);
        expect(app.history.items, hasLength(12));
        expect(app.history.expiry.days, 30);
        expect(deletions(app), 0);
        await openByClick(tester);
        await app.esc();
      });
    }

    for (final second in ['After 7 days', 'After 30 days', 'Never']) {
      testApp('1 day then $second: 1 day is asked and saved, once', (
        tester,
      ) async {
        final app = await settingsTab(tester);
        await openByClick(tester);
        await twice(tester, 'After 1 day', second);
        expect(find.textContaining('after 1 day?'), findsOneWidget);
        expect(app.history.items, hasLength(12));
        await tester.tap(answer('Delete'));
        await tester.pumpAndSettle();
        expect(app.history.expiry.days, 1);
        expect(app.history.items, isEmpty);
        expect(deletions(app), 1);
      });
    }

    testApp('7 days then 1 day: 7 days is asked and saved', (tester) async {
      final app = await settingsTab(tester);
      await openByClick(tester);
      await twice(tester, 'After 7 days', 'After 1 day');
      expect(find.textContaining('after 7 days?'), findsOneWidget);
      await tester.tap(answer('Delete'));
      await tester.pumpAndSettle();
      expect(app.history.expiry.days, 7);
      expect(deletions(app), 1);
    });

    for (final first in ['Never', 'After 30 days']) {
      testApp('$first then 1 day: the first wins, nothing is asked or '
          'deleted', (tester) async {
        final app = await settingsTab(tester);
        await openByClick(tester);
        await twice(tester, first, 'After 1 day');
        expect(question, findsNothing);
        expect(openMenus, findsNothing);
        app.expectMainPage();
        expectCleanPage(tester);
        expect(app.history.expiry.days, first == 'Never' ? 0 : 30);
        expect(app.history.items, hasLength(12));
      });
    }
  });

  group('keys on the closed menu', () {
    for (final MapEntry(key: how, value: key) in openKeys.entries) {
      testApp('$how once opens one menu', (tester) async {
        final app = await settingsTab(tester);
        await focusMenu(tester);
        await tester.hit(key);
        await tester.pumpAndSettle();
        expect(openMenus, findsOneWidget);
        await app.esc();
        expect(openMenus, findsNothing);
        expect(menuNode(tester).hasPrimaryFocus, isTrue);
        expectCleanPage(tester);
      });

      testApp('$how held, repeating before the next frame: one menu', (
        tester,
      ) async {
        final app = await settingsTab(tester);
        await focusMenu(tester);
        await tester.sendKeyDownEvent(key, platform: platformFor(key));
        await tester.idle();
        await tester.sendKeyRepeatEvent(key, platform: platformFor(key));
        await tester.idle();
        await tester.sendKeyRepeatEvent(key, platform: platformFor(key));
        await tester.sendKeyUpEvent(key, platform: platformFor(key));
        await tester.pumpAndSettle();
        expect(openMenus, findsOneWidget);
        await app.esc();
        expect(openMenus, findsNothing);
        app.expectMainPage();
      });

      testApp('$how twice in one frame: one menu', (tester) async {
        final app = await settingsTab(tester);
        await focusMenu(tester);
        await tester.hit(key);
        await tester.idle();
        await tester.hit(key);
        await tester.pumpAndSettle();
        expect(openMenus, findsOneWidget);
        await app.esc();
        expect(openMenus, findsNothing);
        app.expectMainPage();
      });
    }

    testApp('Tab and Shift+Tab leave and come back; arrows open nothing', (
      tester,
    ) async {
      final app = await settingsTab(tester);
      await focusMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(menuNode(tester).hasPrimaryFocus, isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(menuNode(tester).hasPrimaryFocus, isTrue);
      for (final arrow in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
      ]) {
        await focusMenu(tester);
        await tester.sendKeyEvent(arrow);
        await tester.pumpAndSettle();
        expect(openMenus, findsNothing);
      }
      app.expectMainPage();
    });
  });

  group('the menu button is not left dead', () {
    /// Enter, numpad Enter, Space and a screen reader each open it once.
    Future<void> expectAlive(WidgetTester tester) async {
      for (final key in openKeys.values) {
        await focusMenu(tester);
        await tester.hit(key);
        await tester.pumpAndSettle();
        expect(openMenus, findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(openMenus, findsNothing);
      }
      act(tester, menu);
      await tester.pumpAndSettle();
      expect(openMenus, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(openMenus, findsNothing);
    }

    testApp('after Cancel, after Delete and its toast', (tester) async {
      final app = await settingsTab(tester);
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      await tester.tap(answer('Cancel'));
      await tester.pumpAndSettle();
      await expectAlive(tester);
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      await tester.tap(answer('Delete'));
      await tester.pump();
      expect(find.byType(SnackBar), findsOneWidget);
      await expectAlive(tester);
      app.expectMainPage();
    });

    testApp('after the picker showed over it, and after the window hid', (
      tester,
    ) async {
      final app = await settingsTab(tester);
      await app.openPicker();
      await app.esc();
      await tester.pumpAndSettle();
      await expectAlive(tester);
      void state(AppLifecycleState s) =>
          tester.binding.handleAppLifecycleStateChanged(s);
      addTearDown(() => state(AppLifecycleState.resumed));
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      await tester.pump();
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await expectAlive(tester);
    });

    testApp('with another dialog on top it does nothing, and works after', (
      tester,
    ) async {
      final app = await settingsTab(tester);
      await focusMenu(tester);
      final button = tester.getSemantics(menu);
      final owner = button.owner!;
      unawaited(
        showDialog<void>(
          context: tester.element(menu),
          builder: (_) => const AlertDialog(content: Text('on top')),
        ),
      );
      // Before the dialog's first frame the button still has the keys.
      for (final key in openKeys.values) {
        await tester.hit(key);
      }
      owner.performAction(button.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(openMenus, findsNothing);
      expect(find.text('on top'), findsOneWidget);
      await app.esc();
      await expectAlive(tester);
    });

    testApp('a screen reader press on the button with the question up does '
        'nothing', (tester) async {
      final app = await settingsTab(tester);
      final button = tester.getSemantics(menu);
      final owner = button.owner!;
      await openByClick(tester);
      act(tester, option('After 1 day'));
      await tester.idle();
      owner.performAction(button.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(openMenus, findsNothing);
      expect(question, findsOneWidget);
      await app.esc();
      expectCleanPage(tester);
    });

    testApp('a quit from the tray with the question up quits, nothing '
        'deleted', (tester) async {
      final app = await settingsTab(tester);
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      await app.quit.quitFromTray();
      await tester.pumpAndSettle();
      expect(app.quitSteps, contains('close history'));
      expect(deletions(app), 0);
      expect(tester.takeException(), isNull);
    });
  });

  // The page alone, on a store that can fail.
  group('after a failure', () {
    Future<(HistoryService, _Store)> show(WidgetTester tester) async {
      final store = _Store(MemoryHistoryStore());
      final source = FakeClipboardSource();
      var clock =
          DateTime.now().millisecondsSinceEpoch -
          10 * Duration.millisecondsPerDay;
      final service = HistoryService(
        store: store,
        source: source,
        log: FakeLog(),
        clock: () => clock,
      )..start();
      addTearDown(service.dispose);
      source.copy('one');
      source.copy('two');
      clock += 10 * Duration.millisecondsPerDay;
      expect(service.expiry.setDays(30), 0);
      tester.view.physicalSize = WholeApp.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: KusungaTokens.themeData(Brightness.light),
          home: SettingsScreen(service: service, onShowPrivacy: () {}),
        ),
      );
      await tester.pumpAndSettle();
      return (service, store);
    }

    Future<void> reopens(WidgetTester tester) async {
      expectCleanPage(tester);
      for (final key in openKeys.values) {
        await focusMenu(tester);
        await tester.hit(key);
        await tester.pumpAndSettle();
        expect(openMenus, findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
    }

    testApp('the count failed: only Cancel works, and the menu reopens', (
      tester,
    ) async {
      final (service, store) = await show(tester);
      store.failCount = true;
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      expect(find.textContaining("Couldn't count"), findsOneWidget);
      await tester.tap(answer('Delete'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await tester.tap(answer('Cancel'));
      await tester.pumpAndSettle();
      expect(service.items, hasLength(2));
      expect(service.expiry.days, 30);
      await reopens(tester);
    });

    testApp('the delete failed: said so, nothing gone, and the menu reopens', (
      tester,
    ) async {
      final (service, store) = await show(tester);
      store.failWrites = true;
      await openByClick(tester);
      await twice(tester, 'After 1 day');
      await tester.tap(answer('Delete'));
      await tester.pump();
      expect(find.text("Couldn't delete. Try again."), findsOneWidget);
      await tester.pumpAndSettle();
      expect(service.items, hasLength(2));
      expect(service.expiry.days, 30);
      await reopens(tester);
    });

    testApp('the save failed with nothing to delete: the menu reopens', (
      tester,
    ) async {
      final (service, store) = await show(tester);
      store.failWrites = true;
      await openByClick(tester);
      await twice(tester, 'Never');
      expect(find.text("Couldn't save. Try again."), findsOneWidget);
      expect(service.expiry.days, 30);
      await reopens(tester);
    });
  });

  testApp('a screen reader finds one node and one action for the menu', (
    tester,
  ) async {
    await settingsTab(tester);
    final found = <SemanticsData>[];
    void visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.label.contains('Auto-delete history') ||
          data.identifier == 'settings-auto-delete' ||
          data.label.contains('After 30 days')) {
        found.add(data);
      }
      // A merged node's children are not nodes of their own.
      if (node.mergeAllDescendantsIntoThisNode) return;
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    var root = tester.getSemantics(menu);
    while (root.parent != null) {
      root = root.parent!;
    }
    visit(root);
    expect(found, hasLength(1));
    expect(found.single.hasAction(SemanticsAction.tap), isTrue);
  });
}
