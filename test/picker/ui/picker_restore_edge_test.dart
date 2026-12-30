// M1.15 (b), edges of giving the focus back and of stopping the page's
// animations: the app going to the background, a tab changed or a dialog
// closed while the page is hidden, several pickers and toasts in a row, and
// a scroll or an Undo that is still running.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/history/ui/history_host.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/ui/picker_layer.dart';
import 'package:kusunga/picker/ui/picker_panel.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:kusunga/theme/tokens.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/fakes.dart';
import '../../support/whole_app.dart';
import '../fake_picker_port.dart';

const _both = TargetPlatformVariant({
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

FocusNode? get _focus => FocusManager.instance.primaryFocus;

Future<WholeApp> _start(WidgetTester tester, {int items = 12}) async {
  final app = WholeApp(tester);
  await app.show(items: items);
  app.followWindow();
  return app;
}

/// The editor with the focus in Content and a selection made backwards.
const _selection = TextSelection(baseOffset: 7, extentOffset: 2);

Future<WholeApp> _inContent(WidgetTester tester) async {
  final app = await _start(tester);
  await app.openEditor();
  app.node('content').requestFocus();
  await tester.pumpAndSettle();
  app.text('content').selection = _selection;
  await tester.pumpAndSettle();
  return app;
}

void _expectInContent(WholeApp app) {
  expect(app.node('content').hasPrimaryFocus, isTrue, reason: '$_focus');
  expect(app.text('content').selection, _selection);
  expect(app.text('content').text, '07700 900999');
}

void _lifecycle(WidgetTester tester, AppLifecycleState state) =>
    tester.binding.handleAppLifecycleStateChanged(state);

Future<void> _toastAndBack(WidgetTester tester, WholeApp app) async {
  app.picker.showCopiedToast();
  await tester.pump();
  expect(app.picker.mode, WindowMode.toast);
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
  expect(app.picker.mode, WindowMode.manage);
}

/// A question with "Delete" and, as its usual button, "Cancel", over whatever
/// is on top.
void _ask(WidgetTester tester) => showDialog<void>(
  context: tester.element(find.text('Privacy', skipOffstage: false).first),
  builder: (_) => AlertDialog(
    actions: [
      TextButton(onPressed: () {}, child: const Text('Delete')),
      TextButton(
        autofocus: true,
        onPressed: () {},
        child: const Text('Cancel'),
      ),
    ],
  ),
);

void _closeQuestion(WidgetTester tester) => Navigator.of(
  tester.element(find.text('Delete', skipOffstage: false).last),
).pop();

/// The label of the button that has the focus, if a button has it.
String? get _button {
  final child = _focus?.context
      ?.findAncestorWidgetOfExactType<TextButton>()
      ?.child;
  return child is Text ? child.data : null;
}

void main() {
  testWidgets('toasts while Kusunga is in the background (typed shortcuts in '
      'another app): the selection is there when it comes back', (
    tester,
  ) async {
    addTearDown(() => _lifecycle(tester, AppLifecycleState.resumed));
    final app = await _inContent(tester);
    _lifecycle(tester, AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await _toastAndBack(tester, app);
    }
    _lifecycle(tester, AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    _expectInContent(app);
  }, variant: _both);

  for (final (name, gone) in [
    ('not drawn', AppLifecycleState.hidden),
    ('not in front', AppLifecycleState.inactive),
  ]) {
    testWidgets('the picker closes by a click outside while Kusunga is $name: '
        'the selection is there when it comes back', (tester) async {
      addTearDown(() => _lifecycle(tester, AppLifecycleState.resumed));
      final app = await _inContent(tester);
      await app.openPicker();
      _lifecycle(tester, AppLifecycleState.inactive);
      if (gone == AppLifecycleState.hidden) _lifecycle(tester, gone);
      await tester.pump();
      app.port.dismiss();
      await tester.pump();
      await tester.pump();
      if (gone == AppLifecycleState.hidden) {
        _lifecycle(tester, AppLifecycleState.inactive);
      }
      _lifecycle(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(app.picker.mode, WindowMode.manage);
      _expectInContent(app);
    }, variant: _both);
  }

  testWidgets('pickers and a toast opened and closed within a frame: the same '
      'control has the focus', (tester) async {
    final app = await _start(tester);
    await tester.tap(find.textContaining('item 12'));
    await tester.pumpAndSettle();
    final row = _focus;
    for (var i = 0; i < 4; i++) {
      app.port.press();
      await tester.idle();
      app.port.dismiss();
      await tester.idle();
      app.picker.showCopiedToast();
      app.port.press();
      await tester.idle();
      app.port.dismiss();
      await tester.idle();
    }
    await tester.pumpAndSettle();
    expect(app.picker.mode, WindowMode.manage);
    expect(_focus, same(row));
  }, variant: _both);

  testWidgets('after the picker the focus stays where the user moves it', (
    tester,
  ) async {
    final app = await _start(tester);
    await tester.tap(find.textContaining('item 12'));
    await tester.pumpAndSettle();
    final row = _focus;
    await app.openPicker();
    await app.esc();
    expect(_focus, same(row));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final moved = _focus;
    expect(moved, isNot(same(row)));
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(_focus, same(moved));
  }, variant: _both);

  testWidgets('a question over the edit closes behind the picker: the field '
      'under it has the focus again', (tester) async {
    final app = await _inContent(tester);
    await app.esc();
    expect(find.text('Discard changes?'), findsOneWidget);
    await app.openPicker();
    Navigator.of(
      tester.element(find.text('Discard changes?', skipOffstage: false)),
    ).pop(false);
    await tester.pumpAndSettle();
    await app.esc();
    expect(app.node('content').hasPrimaryFocus, isTrue, reason: '$_focus');
    expect(app.text('content').text, '07700 900999');
  }, variant: _both);

  testWidgets('the Type menu is open: the same choice has the focus after the '
      'picker, and Esc closes only the menu', (tester) async {
    final app = await _start(tester);
    await app.openEditor();
    await tester.tap(app.hook('snippet-editor-type'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final choice = _focus;
    final menu = find.bySubtype<PopupMenuItem<SnippetType>>();
    expect(menu, findsWidgets);
    await app.openPicker();
    expect(find.byType(PickerPanel), findsOneWidget);
    await app.esc();
    expect(_focus, same(choice));
    await app.esc();
    expect(menu, findsNothing);
    expect(app.hook('snippet-editor'), findsOneWidget);
    expect(_focus, isNot(isA<FocusScopeNode>()));
  }, variant: _both);

  for (final (name, show) in <(String, void Function(BuildContext))>[
    ('Privacy', HistoryHost.showIgnoredApps),
    ('Settings', HistoryHost.showPickerShortcut),
  ]) {
    testWidgets('the tab changes to $name behind the picker: the focus is not '
        'in the hidden History tab, and Tab works', (tester) async {
      final app = await _start(tester);
      await tester.tap(find.textContaining('item 12'));
      await tester.pumpAndSettle();
      final row = _focus;
      await app.openPicker();
      show(tester.element(find.text('Privacy', skipOffstage: false).first));
      await tester.pumpAndSettle();
      await app.esc();
      expect(_focus, isNot(same(row)));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_focus, isNot(isA<FocusScopeNode>()), reason: 'keyboard is dead');
      expect(_focus, isNot(same(row)));
    }, variant: _both);
  }

  testWidgets('a list still scrolling when the shortcut is pressed stops '
      'asking for frames, and is at rest after the picker', (tester) async {
    final app = await _start(tester, items: 100);
    final list = find.byType(CustomScrollView).first;
    final position = tester.widget<CustomScrollView>(list).controller!.position;
    await tester.fling(list, const Offset(0, -300), 2000);
    await tester.pump(const Duration(milliseconds: 30));
    expect(position.isScrollingNotifier.value, isTrue);
    app.port.press();
    // The picker's own animations take 300 ms; the fling takes longer.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PickerPanel), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(seconds: 5));
    await app.esc();
    expect(position.isScrollingNotifier.value, isFalse);
    expect(position.pixels, greaterThan(0));
  }, variant: _both);

  for (final (name, before) in [('in the same frame as', 0), ('after', 1000)]) {
    testWidgets('the shortcut $name a delete, held for 10 s: Undo still goes '
        'away', (tester) async {
      final app = await _start(tester);
      await tester.tap(find.textContaining('item 12'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      if (before > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: before));
      }
      await app.openPicker();
      await tester.pump(const Duration(seconds: 10));
      await app.esc();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsNothing);
      expect(app.history.items, hasLength(11));
    }, variant: _both);
  }

  testWidgets('a question opens in the frame that brings the page back: after '
      'it, the control from before the picker has the focus', (tester) async {
    final app = await _start(tester);
    await tester.tap(find.textContaining('item 12'));
    await tester.pumpAndSettle();
    final row = _focus;
    await app.openPicker();
    // After that frame is built, and before the focus is given back.
    tester.binding.addPostFrameCallback((_) => _ask(tester));
    await app.esc();
    expect(_button, 'Cancel');
    _closeQuestion(tester);
    await tester.pumpAndSettle();
    expect(_focus, same(row));
  }, variant: _both);

  testWidgets('a question opens in the frame that brings the edit back: after '
      'it, the field has its selection', (tester) async {
    final app = await _inContent(tester);
    await app.openPicker();
    tester.binding.addPostFrameCallback((_) => _ask(tester));
    await app.esc();
    expect(_button, 'Cancel');
    _closeQuestion(tester);
    await tester.pumpAndSettle();
    _expectInContent(app);
  }, variant: _both);

  testWidgets('a question over another closes behind the picker: the button '
      'the user was on has the focus, not the usual one', (tester) async {
    final app = await _start(tester);
    _ask(tester);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    final chosen = _focus;
    final label = _button;
    expect(label, 'Delete');
    _ask(tester);
    await tester.pumpAndSettle();
    await app.openPicker();
    _closeQuestion(tester);
    await tester.pumpAndSettle();
    await app.esc();
    expect(_focus, same(chosen));
  }, variant: _both);

  testWidgets('a control that went while hidden, as a question opened, does '
      'not take the focus when it comes back', (tester) async {
    final node = FocusNode(debugLabel: 'outlives its button');
    addTearDown(node.dispose);
    var there = true;
    late StateSetter change;
    final port = FakePickerPort();
    final navigator = GlobalKey<NavigatorState>();
    final picker = PickerController(port: port, log: FakeLog(), isMac: true);
    addTearDown(picker.dispose);
    await picker.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: KusungaTokens.themeData(Brightness.light),
        navigatorKey: navigator,
        builder: (_, child) =>
            PickerLayer(picker: picker, navigator: navigator, child: child!),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, set) {
              change = set;
              return Column(
                children: [
                  if (there)
                    TextButton(
                      focusNode: node,
                      onPressed: () {},
                      child: const Text('Comes and goes'),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pumpAndSettle();
    picker.showCopiedToast();
    await tester.pumpAndSettle();
    change(() => there = false);
    await tester.pumpAndSettle();
    tester.binding.addPostFrameCallback(
      (_) => showDialog<void>(
        context: navigator.currentContext!,
        builder: (_) => AlertDialog(
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () {},
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(_button, 'Cancel');
    change(() => there = true);
    await tester.pumpAndSettle();
    expect(_button, 'Cancel');
  }, variant: _both);
}
