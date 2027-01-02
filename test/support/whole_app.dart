import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/app.dart';
import 'package:kusunga/data/data_eraser.dart';
import 'package:kusunga/data/export_format.dart';
import 'package:kusunga/history/clip_item.dart';
import 'package:kusunga/history/history_service.dart';
import 'package:kusunga/history/sqlite_history_store.dart';
import 'package:kusunga/lifecycle/app_lifecycle.dart';
import 'package:kusunga/lifecycle/quit_flow.dart';
import 'package:kusunga/lifecycle/quit_guard.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/settings/ui/your_data_section.dart';
import 'package:kusunga/shortcuts/shortcut_service.dart';
import 'package:kusunga/shortcuts/typed_shortcuts_port.dart';
import 'package:kusunga/snippets/snippet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../picker/fake_picker_port.dart';
import '../shortcuts/fake_typed_shortcuts_port.dart';
import 'close_service.dart';
import 'fakes.dart';

final onMac = TargetPlatformVariant.only(TargetPlatform.macOS);

/// The whole app as main.dart builds it, with every dialog and page in reach
/// (M1.15). Only the native side and the file dialogs are fakes. For the typed
/// shortcuts card the test needs to run as a Mac ([onMac]).
class WholeApp {
  WholeApp(this.tester);

  final WidgetTester tester;

  static const size = Size(800, 632);

  /// The picker's window (macos/Runner/PickerWindow.swift).
  static const pickerSize = Size(560, 420);
  static const toastSize = Size(360, 96);

  final port = FakePickerPort();
  final typed = FakeTypedShortcutsPort()
    ..apps = const [
      RunningApp(appId: 'com.example.notes', name: 'Notes'),
      RunningApp(appId: 'com.example.mail', name: 'Mail'),
    ];
  final files = FakeFilePort();
  final source = FakeClipboardSource();
  final log = FakeLog();
  final settings = <String, String>{'typed_shortcuts_on': '0'};
  final quitSteps = <String>[];

  /// The window sizes native code sets, in step with the port's calls.
  var _followWindow = false;

  late final HistoryService history;
  late final PickerController picker;
  late final QuitFlow quit;
  late final Directory dir;
  late final int snippet;
  int quits = 0;

  Finder hook(String id) => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.identifier == id,
  );

  /// [items] history items ("item 1" is the oldest) and one snippet.
  Future<void> show({int items = 12, int? daysOld}) async {
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    dir = Directory.systemTemp.createTempSync('kusunga_app_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final now = DateTime.now().millisecondsSinceEpoch;
    var clock = now - (daysOld ?? 0) * Duration.millisecondsPerDay;
    final store = SqliteHistoryStore.open(
      path: p.join(dir.path, 'kusunga.db'),
      keyHex: '0123456789abcdef' * 4,
    );
    history = HistoryService(
      store: store,
      source: source,
      log: log,
      snippetStore: store.snippetStore(),
      ignoredAppStore: store.ignoredAppStore(),
      clock: () => clock,
    )..start();
    addCloseTearDown(history);
    for (var i = 1; i <= items; i++) {
      source.copy('item $i');
    }
    clock = now;
    snippet = history.snippets
        .save(name: 'Mobile', content: '07700 900123', type: SnippetType.phone)
        .id!;
    picker = PickerController(port: port, log: log, isMac: isMac);
    addTearDown(picker.dispose);
    await picker.start();
    await picker.attach(history);
    final shortcuts = ShortcutService(
      port: typed,
      snippets: history.snippets,
      ignoredApps: history.ignoredApps,
      readSetting: (k) => settings[k],
      writeSetting: (k, v) {
        settings[k] = v;
        return true;
      },
      log: log,
      isWindows: !isMac,
      available: true,
      onCopied: picker.showCopiedToast,
    );
    addTearDown(shortcuts.dispose);
    await tester.runAsync(shortcuts.start);
    final guard = QuitGuard();
    quit = QuitFlow(
      lifecycle: AppLifecycle(),
      closeHistory: () async => quitSteps.add('close history'),
      stopTray: () async => quitSteps.add('stop tray'),
      stopWindow: () async => quitSteps.add('stop window'),
      guard: guard,
      showWindow: () async {
        await picker.prepareManageWindow();
        quitSteps.add('show window');
        return true;
      },
    );
    const lifecycle = MethodChannel('com.wnasoni.kusunga/lifecycle');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(lifecycle, (call) async {
      quitSteps.add('native ${call.method}');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      KusungaApp(
        history: Future.value(history),
        picker: picker,
        quitGuard: guard,
        shortcuts: Future.value(shortcuts),
        yourData: YourDataSetup(
          files: files,
          log: log,
          eraser: () => DataEraser(
            target: const NoDataEraseTarget(),
            log: log,
            stopFileLog: () {},
          ),
          quit: () async => quits++,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tab(String name) async {
    await tester.tap(hook('main-tab-$name'));
    await tester.pumpAndSettle();
  }

  /// Brings [id] into view and clicks it.
  Future<void> press(String id) async {
    await tester.ensureVisible(hook(id));
    await tester.pumpAndSettle();
    await tester.tap(hook(id));
  }

  /// Settles work that reads or writes real files, too.
  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }
  }

  /// The main page is there and usable, with nothing over it.
  void expectMainPage() {
    expect(hook('main-tab-history'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(LicensePage), findsNothing);
  }

  /// A Kusunga export with one new snippet, for Import.
  void prepareImport() {
    files.openPath = p.join(dir.path, 'kusunga-export.json');
    final now = DateTime.now().millisecondsSinceEpoch;
    File(files.openPath!).writeAsStringSync(
      encodeExport(
        ExportBundle(
          snippets: const [
            ExportSnippet(
              name: 'Imported',
              content: 'imported',
              type: SnippetType.other,
              position: 0,
            ),
          ],
          history: [
            ExportHistoryItem(
              content: 'imported item',
              kind: ClipKind.text,
              createdAt: now,
              lastCopiedAt: now,
            ),
          ],
          settings: const ExportSettings(),
        ),
        exportedAt: DateTime.utc(2026),
      ),
    );
  }

  Future<void> openClearHistory() async {
    await tab('history');
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear history'));
    await tester.pumpAndSettle();
  }

  Future<void> openExport() async {
    await tab('settings');
    await press('your-data-export');
    await tester.pumpAndSettle();
  }

  Future<void> openImport() async {
    prepareImport();
    await tab('settings');
    await press('your-data-import');
    await settle();
  }

  Future<void> openDeleteEverything() async {
    await tab('settings');
    await press('your-data-delete-everything');
    await tester.pumpAndSettle();
  }

  /// Settings › Keep: 10 items.
  Future<void> openKeep() async {
    await tab('settings');
    final field = find.byKey(const Key('limit-field'));
    await tester.ensureVisible(field);
    await tester.enterText(field, '10');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  /// Settings › Auto-delete: after 1 day (needs items older than that).
  Future<void> openAutoDelete() async {
    await tab('settings');
    final menu = find.byKey(const Key('auto-delete-menu'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('After 1 day').last);
    await tester.pumpAndSettle();
  }

  Future<void> openTypedCard() async {
    typed.onStatus = TypedShortcutStatus.needsPermission;
    await tab('snippets');
    await press('typed-shortcuts-switch');
    await tester.pumpAndSettle();
  }

  Future<void> openChooseApp() async {
    await tab('privacy');
    await press('typed-shortcuts-add-app');
    await tester.pumpAndSettle();
  }

  Future<void> openLicences() async {
    await tab('settings');
    await press('about-view-licences');
    await settle();
  }

  Finder field(String name) => find.descendant(
    of: hook('snippet-editor-$name'),
    matching: find.byType(TextField, skipOffstage: false),
  );
  TextEditingController text(String name) =>
      tester.widget<TextField>(field(name)).controller!;
  FocusNode node(String name) =>
      tester.widget<TextField>(field(name)).focusNode!;

  /// The editor on "Mobile", with an unsaved change in Content.
  Future<void> openEditor({String? content = '07700 900999'}) async {
    await tab('snippets');
    await tester.tap(find.textContaining('Mobile').first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    expect(hook('snippet-editor'), findsOneWidget);
    if (content != null) {
      await tester.enterText(field('content'), content);
      await tester.pump(const Duration(milliseconds: 600));
    }
  }

  /// Native code resizes the window once Dart has switched to the picker or
  /// the toast, before Flutter draws the next frame.
  void followWindow() {
    if (_followWindow) return;
    _followWindow = true;
    picker.addListener(() {
      tester.view.physicalSize = switch (picker.mode) {
        WindowMode.manage => size,
        WindowMode.picker => pickerSize,
        WindowMode.toast => toastSize,
      };
    });
  }

  Future<void> openPicker() async {
    followWindow();
    port.press();
    await tester.pumpAndSettle();
  }

  Future<void> esc() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }
}
