// M1.15 (d), edges: the Type field in the whole app, with a save that is
// refused, a held key, and the near misses of the save keys.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/whole_app.dart';

const _both = TargetPlatformVariant({
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

LogicalKeyboardKey get _saveModifier =>
    defaultTargetPlatform == TargetPlatform.macOS
    ? LogicalKeyboardKey.metaLeft
    : LogicalKeyboardKey.controlLeft;

final _menu = find.byWidgetPredicate((w) => w is PopupMenuItem<SnippetType>);

Future<void> _focusType(WidgetTester tester, WholeApp app) async {
  final inside = find.descendant(
    of: app.hook('snippet-editor-type'),
    matching: find.byType(InputDecorator),
  );
  Focus.of(tester.element(inside)).requestFocus();
  await tester.pumpAndSettle();
}

Future<void> _chord(
  WidgetTester tester,
  List<LogicalKeyboardKey> modifiers,
  LogicalKeyboardKey key, {
  int repeats = 0,
}) async {
  for (final m in modifiers) {
    await tester.sendKeyDownEvent(m);
  }
  await tester.sendKeyDownEvent(key);
  for (var i = 0; i < repeats; i++) {
    await tester.sendKeyRepeatEvent(key);
  }
  await tester.sendKeyUpEvent(key);
  for (final m in modifiers) {
    await tester.sendKeyUpEvent(m);
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a refused save from Type: the empty Name gets the focus and no '
      'menu opens', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    await app.openEditor();
    await tester.enterText(app.field('name'), '');
    await _focusType(tester, app);
    await _chord(tester, [_saveModifier], LogicalKeyboardKey.enter);
    expect(_menu, findsNothing);
    expect(app.hook('snippet-editor'), findsOneWidget);
    expect(app.node('name').hasPrimaryFocus, isTrue);
    expect(app.history.snippets.textOf(app.snippet), '07700 900123');
    // Enter alone on Type still opens the menu afterwards.
    await _focusType(tester, app);
    await _chord(tester, [], LogicalKeyboardKey.enter);
    expect(_menu, findsNWidgets(SnippetType.values.length));
  }, variant: _both);

  testWidgets('a held save key on Type saves once and leaves the page', (
    tester,
  ) async {
    final app = WholeApp(tester);
    await app.show();
    await app.openEditor();
    await _focusType(tester, app);
    await _chord(tester, [_saveModifier], LogicalKeyboardKey.enter, repeats: 3);
    app.expectMainPage();
    expect(app.history.snippets.items, hasLength(1));
    expect(app.history.snippets.textOf(app.snippet), '07700 900999');
  }, variant: _both);

  testWidgets('Space with Cmd or Ctrl, and Enter with two modifiers, neither '
      'open the menu nor save', (tester) async {
    final app = WholeApp(tester);
    await app.show();
    await app.openEditor();
    await _focusType(tester, app);
    for (final m in [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.controlLeft,
    ]) {
      await _chord(tester, [m], LogicalKeyboardKey.space);
    }
    await _chord(tester, [
      _saveModifier,
      LogicalKeyboardKey.shiftLeft,
    ], LogicalKeyboardKey.enter);
    await _chord(tester, [
      _saveModifier,
      LogicalKeyboardKey.altLeft,
    ], LogicalKeyboardKey.enter);
    expect(_menu, findsNothing);
    expect(app.hook('snippet-editor'), findsOneWidget);
    expect(app.history.snippets.textOf(app.snippet), '07700 900123');
  }, variant: _both);
}
