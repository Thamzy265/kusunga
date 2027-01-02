// M1.15 (d): the save keys work from every field of the editor, the Type
// field included, and Enter or Space alone still opens the type menu
// (docs/ui/saved-snippets.md, "Save keys").
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/snippets/memory_snippet_store.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:kusunga/snippets/snippet_service.dart';
import 'package:kusunga/snippets/ui/snippet_editor.dart';
import 'package:kusunga/theme/tokens.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/fakes.dart';

void main() {
  late SnippetService service;
  late int id;
  var closed = 0;

  setUp(() {
    service = SnippetService(
      store: MemorySnippetStore(),
      log: FakeLog(),
      editable: true,
      writeClipboard: (_) async => true,
    );
    id = service
        .save(name: 'Mobile', content: '07700 900123', type: SnippetType.phone)
        .id!;
    closed = 0;
  });

  final editor = find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.identifier == 'snippet-editor',
  );
  final menu = find.byWidgetPredicate((w) => w is PopupMenuItem<SnippetType>);

  Future<void> openEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 632);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: KusungaTokens.themeData(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await showSnippetEditor(
                  context,
                  service: service,
                  start: SnippetEditorStart.edit(service.items.single),
                );
                closed++;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '07700 900999');
    await tester.pump(const Duration(milliseconds: 600));
  }

  void focusField(WidgetTester tester, String field) {
    // The nodes have these names in the editor.
    FocusNode? found;
    void visit(FocusNode node) {
      if (node.debugLabel == 'snippet $field') found = node;
      node.children.forEach(visit);
    }

    visit(FocusManager.instance.rootScope);
    found!.requestFocus();
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    LogicalKeyboardKey? holding,
    int times = 1,
  }) async {
    if (holding != null) await tester.sendKeyDownEvent(holding);
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(key);
    }
    if (holding != null) await tester.sendKeyUpEvent(holding);
    await tester.pumpAndSettle();
  }

  for (final field in ['name', 'type', 'shortcut', 'content']) {
    for (final (name, modifier) in [
      ('Cmd', LogicalKeyboardKey.metaLeft),
      ('Ctrl', LogicalKeyboardKey.controlLeft),
    ]) {
      for (final (keyName, key) in [
        ('Enter', LogicalKeyboardKey.enter),
        ('keypad Enter', LogicalKeyboardKey.numpadEnter),
      ]) {
        testWidgets('$name+$keyName saves from the $field field', (
          tester,
        ) async {
          await openEditor(tester);
          focusField(tester, field);
          await tester.pump();
          await press(tester, key, holding: modifier);
          expect(menu, findsNothing);
          expect(editor, findsNothing);
          expect(service.textOf(id), '07700 900999');
          expect(closed, 1);
        });
      }
    }
  }

  testWidgets('Cmd+Enter twice in one frame on Type saves once and closes '
      'only the editor', (tester) async {
    await openEditor(tester);
    focusField(tester, 'type');
    await tester.pump();
    await press(
      tester,
      LogicalKeyboardKey.enter,
      holding: LogicalKeyboardKey.metaLeft,
      times: 2,
    );
    expect(editor, findsNothing);
    expect(find.text('open'), findsOneWidget);
    expect(service.items, hasLength(1));
    expect(closed, 1);
  });

  for (final (name, key) in [
    ('Enter', LogicalKeyboardKey.enter),
    ('Space', LogicalKeyboardKey.space),
  ]) {
    testWidgets('$name alone on Type opens the menu, once for two presses in '
        'one frame', (tester) async {
      await openEditor(tester);
      focusField(tester, 'type');
      await tester.pump();
      await press(tester, key, times: 2);
      expect(menu, findsNWidgets(SnippetType.values.length));
      expect(editor, findsOneWidget);
      expect(service.textOf(id), '07700 900123');
    });

    for (final (modifierName, modifier) in [
      ('Shift', LogicalKeyboardKey.shiftLeft),
      ('Option', LogicalKeyboardKey.altLeft),
    ]) {
      testWidgets('$modifierName+$name on Type does nothing', (tester) async {
        await openEditor(tester);
        focusField(tester, 'type');
        await tester.pump();
        await press(tester, key, holding: modifier);
        expect(menu, findsNothing);
        expect(editor, findsOneWidget);
        expect(service.textOf(id), '07700 900123');
      });
    }
  }
}
