// M1.14 tester: can the user be left unable to quit, or get two questions?
// (docs/design/ask-before-quit.md, "Failure plan"). The editor is a fake;
// native is played on the lifecycle channel as TerminationCoordinator does.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/lifecycle/app_lifecycle.dart';
import 'package:kusunga/lifecycle/quit_flow.dart';
import 'package:kusunga/lifecycle/quit_guard.dart';

class _Work implements UnsavedWork {
  bool unsaved = true;
  int asked = 0;
  Completer<bool>? answer;

  @override
  bool get hasUnsavedChanges => unsaved;

  @override
  Future<bool> askBeforeQuit() {
    if (!unsaved) return Future.value(true);
    asked++;
    return (answer = Completer<bool>()).future;
  }
}

const _tornDown = ['stop tray', 'stop window', 'close history', 'native quit'];

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.wnasoni.kusunga/lifecycle');

  late List<String> steps;
  late List<String> logs;
  late _Work work;
  late QuitFlow flow;
  late Future<bool> Function() show;
  Object? quitError;
  Future<void>? trayStops;

  setUp(() {
    steps = [];
    logs = [];
    quitError = null;
    trayStops = null;
    show = () async => true;
    final old = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = old);
    messenger.setMockMethodCallHandler(channel, (call) async {
      steps.add('native ${call.method}');
      if (quitError != null) throw quitError!;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    work = _Work();
    flow = QuitFlow(
      lifecycle: AppLifecycle(),
      closeHistory: () async => steps.add('close history'),
      stopTray: () async {
        steps.add('stop tray');
        await trayStops;
      },
      stopWindow: () async => steps.add('stop window'),
      guard: QuitGuard()..register(work),
      showWindow: () {
        steps.add('show window');
        return show();
      },
    )..listenForNativeFlush();
  });

  Future<Object?> native(String method) async {
    ByteData? answer;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
      (data) => answer = data,
    );
    await pumpEventQueue();
    return const StandardMethodCodec().decodeEnvelope(answer!);
  }

  Future<void> trayQuit() async {
    unawaited(flow.quitFromTray().catchError((Object _) {}));
    await pumpEventQueue();
  }

  test('a window step that never answers: no quit is lost for good; once the '
      'edit is saved or discarded, both ways quit', () async {
    show = () => Completer<bool>().future;
    await trayQuit();
    await trayQuit();
    expect(await native('mayQuit'), isFalse);
    expect(work.asked, 0);
    expect(steps.toSet(), {'show window'});

    work.unsaved = false; // Cancel > Discard in the editor.
    expect(await native('mayQuit'), isTrue);
    await trayQuit();
    expect(steps.sublist(steps.length - 4), _tornDown);
  });

  test('a window step that throws is logged with its type only, and the next '
      'quit asks', () async {
    show = () async => throw StateError('SECRET');
    await trayQuit();
    expect(work.asked, 0);
    expect(logs, ['Kusunga: quit question failed (StateError)']);
    show = () async => true;
    await trayQuit();
    expect(work.asked, 1);
  });

  test('a window that fails again and again never tears anything down, and '
      'stops mattering once nothing is unsaved', () async {
    show = () async => false;
    for (var i = 0; i < 5; i++) {
      await trayQuit();
      expect(await native('mayQuit'), isFalse);
      await native('quitStopped');
    }
    expect(steps.toSet(), {'show window'});
    expect(steps, hasLength(10));
    work.unsaved = false;
    await trayQuit();
    expect(steps.sublist(10), _tornDown);
  });

  test('two tray quits and two native quits before the window is up: one '
      'question', () async {
    final window = Completer<bool>();
    show = () => window.future;
    unawaited(flow.quitFromTray());
    unawaited(flow.quitFromTray());
    expect(await native('mayQuit'), isFalse);
    expect(await native('mayQuit'), isFalse);
    await native('quitStopped');
    await native('quitStopped');
    window.complete(true);
    await pumpEventQueue();
    expect(work.asked, 1);
    work.answer!.complete(false);
    await pumpEventQueue();
    expect(steps.toSet(), {'show window'});

    await trayQuit();
    expect(work.asked, 2, reason: 'the flag was cleared');
  });

  test('once the answer is "quit", another native quit is let through: the '
      'history is closed once', () async {
    await trayQuit();
    work
      ..unsaved = false
      ..answer!.complete(true);
    await pumpEventQueue();
    expect(await native('mayQuit'), isTrue);
    await native('flush');
    await trayQuit();
    expect(steps.where((s) => s == 'close history'), hasLength(1));
    expect(steps.where((s) => s == 'native quit'), hasLength(1));
  });

  test('native fails to quit after a "quitStopped" answer: the failure is '
      'logged with its type only and the next quit goes on', () async {
    quitError = PlatformException(code: 'SECRET');
    expect(await native('mayQuit'), isFalse);
    await native('quitStopped');
    work
      ..unsaved = false
      ..answer!.complete(true);
    await pumpEventQueue();
    expect(logs, ['Kusunga: quit failed (PlatformException)']);

    quitError = null;
    steps.clear();
    await trayQuit();
    expect(steps, ['stop tray', 'stop window', 'native quit']);
  });

  test('cancelled quits leave the history open: a later quit closes it '
      'exactly once', () async {
    for (var i = 0; i < 3; i++) {
      await trayQuit();
      work.answer!.complete(false);
      await pumpEventQueue();
    }
    expect(steps, isNot(contains('close history')));
    work.unsaved = false;
    expect(await native('mayQuit'), isTrue);
    await native('flush');
    await native('flush');
    expect(steps.where((s) => s == 'close history'), hasLength(1));
  });

  test('a native quit while a quit that never asks is still stopping the tray '
      'is let through', () async {
    // The history is not closed yet, so only the started quit says so.
    final tray = Completer<void>();
    trayStops = tray.future;
    unawaited(flow.quitNow());
    await pumpEventQueue();
    expect(steps, ['stop tray']);
    expect(await native('mayQuit'), isTrue);
    tray.complete();
    await pumpEventQueue();
    expect(steps, _tornDown);
  });

  test(
    'with no lifecycle handler for the check, mayQuit answers yes',
    () async {
      AppLifecycle().onFlush(() async {});
      expect(await native('mayQuit'), isTrue);
      expect(await native('quitStopped'), isNull);
    },
  );
}
