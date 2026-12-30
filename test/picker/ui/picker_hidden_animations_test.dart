// M1.15 (b), F2: the page's own animations stop while the picker or the toast
// shows, so nothing hidden asks for frames. Dialogs and menus still finish
// opening and closing behind it, so none is half shown when it comes back.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/app.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/ui/picker_panel.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/fakes.dart';
import '../../support/whole_app.dart';
import '../fake_picker_port.dart';

const _both = TargetPlatformVariant({
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

void main() {
  /// Kusunga with its history still opening, long enough for the spinner.
  Future<(PickerController, FakePickerPort)> opening(
    WidgetTester tester,
  ) async {
    final port = FakePickerPort();
    final picker = PickerController(
      port: port,
      log: FakeLog(),
      isMac: defaultTargetPlatform == TargetPlatform.macOS,
    );
    addTearDown(picker.dispose);
    await picker.start();
    await tester.pumpWidget(
      KusungaApp(history: Completer<HistoryService>().future, picker: picker),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    return (picker, port);
  }

  testWidgets('the spinner of an opening history stops behind the picker and '
      'turns again after it', (tester) async {
    final (_, port) = await opening(tester);
    port.press();
    // The picker's own animations (its fade, its search field) take 300 ms.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PickerPanel), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
  }, variant: _both);

  testWidgets('the spinner stops behind the toast and turns again after it', (
    tester,
  ) async {
    final (picker, _) = await opening(tester);
    picker.showCopiedToast();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(picker.mode, WindowMode.manage);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
  }, variant: _both);

  for (final wait in [0, 40]) {
    final when = wait == 0 ? 'in the same frame' : 'during the animation';

    testWidgets('a dialog closes, the shortcut $when: it is not there in the '
        'first frame after the picker', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      app.followWindow();
      await app.openExport();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // Cancel
      if (wait > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: wait));
      }
      await app.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      app.expectMainPage();
    }, variant: _both);

    testWidgets('a dialog opens, the shortcut $when: it is fully there in the '
        'first frame after the picker', (tester) async {
      final app = WholeApp(tester);
      await app.show();
      app.followWindow();
      await app.tab('settings');
      await app.press('your-data-export');
      if (wait > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: wait));
      }
      await app.openPicker();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      final dialog = tester.element(find.text('Export your data'));
      expect(ModalRoute.of(dialog)!.animation!.isCompleted, isTrue);
    }, variant: _both);
  }

  testWidgets('the Auto-delete list closes with a choice, the shortcut in the '
      'same frame: after the picker its question is there, not the list', (
    tester,
  ) async {
    final app = WholeApp(tester);
    await app.show(daysOld: 3);
    app.followWindow();
    await app.tab('settings');
    final menu = find.byKey(const Key('auto-delete-menu'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('After 1 day').last);
    await app.openPicker();
    await app.esc();
    expect(find.textContaining('Delete items after 1 day?'), findsOneWidget);
    expect(find.text('After 30 days').hitTestable(), findsNothing);
    await app.esc();
    app.expectMainPage();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
  }, variant: _both);
}
