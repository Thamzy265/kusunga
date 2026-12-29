// M1.14 developer: a quit asks before it loses an unsaved snippet edit
// (docs/design/ask-before-quit.md). Both ways in are played here: the tray's
// Quit, and native's `mayQuit` / `quitStopped` / `flush` (Cmd+Q, Dock Quit,
// log out, restart, shut down). The editor is a fake; the real one is in
// test/snippets/ui/snippet_editor_quit_test.dart.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/lifecycle/app_lifecycle.dart';
import 'package:kusunga/lifecycle/quit_flow.dart';
import 'package:kusunga/lifecycle/quit_guard.dart';

class _Work implements UnsavedWork {
  bool unsaved = true;
  Object? checkError;
  Object? askError;
  int asked = 0;
  Completer<bool>? _answer;

  @override
  bool get hasUnsavedChanges {
    if (checkError != null) throw checkError!;
    return unsaved;
  }

  @override
  Future<bool> askBeforeQuit() {
    asked++;
    if (askError != null) throw askError!;
    return (_answer = Completer<bool>()).future;
  }

  /// The user answers. Going on means that nothing is unsaved any more.
  Future<void> answer({required bool quit}) async {
    if (quit) unsaved = false;
    _answer!.complete(quit);
    await pumpEventQueue();
  }
}

const _tornDown = ['stop tray', 'stop window', 'close history', 'native quit'];

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.wnasoni.kusunga/lifecycle');

  late List<String> steps;
  late List<String> logs;
  late QuitGuard guard;
  late _Work work;
  late QuitFlow flow;
  var windowShows = true;
  Object? quitError;

  setUp(() {
    steps = [];
    logs = [];
    windowShows = true;
    quitError = null;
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
    guard = QuitGuard()..register(work);
    flow = QuitFlow(
      lifecycle: AppLifecycle(),
      closeHistory: () async => steps.add('close history'),
      stopTray: () async => steps.add('stop tray'),
      stopWindow: () async => steps.add('stop window'),
      guard: guard,
      showWindow: () async {
        steps.add('show window');
        return windowShows;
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

  /// Cmd+Q, Dock Quit, log out, restart or shut down, as the Swift
  /// TerminationCoordinator does it. True if the app was told it may end.
  Future<bool> nativeQuit() async {
    if (await native('mayQuit') != false) {
      await native('flush');
      return true;
    }
    await native('quitStopped');
    return false;
  }

  Future<void> trayQuit() async {
    unawaited(flow.quitFromTray());
    await pumpEventQueue();
  }

  for (final (name, quit) in [
    ('tray Quit', () => trayQuit()),
    ('native quit', () async => expect(await nativeQuit(), isFalse)),
  ]) {
    group(name, () {
      test('with an unsaved edit: the window shows and the question is '
          'asked; nothing is torn down', () async {
        await quit();
        expect(steps, ['show window']);
        expect(work.asked, 1);
      });

      test('Keep editing: nothing is torn down, and a later quit asks '
          'again', () async {
        await quit();
        await work.answer(quit: false);
        expect(steps, ['show window']);
        await quit();
        expect(steps, ['show window', 'show window']);
        expect(work.asked, 2);
      });

      test('going on quits once and does not ask again', () async {
        await quit();
        await work.answer(quit: true);
        expect(steps, ['show window', ..._tornDown]);
        // The quit that Dart asked for comes back through native.
        expect(await nativeQuit(), isTrue);
        expect(work.asked, 1);
      });

      test('a second quit while the question is open brings the window '
          'forward and asks nothing new', () async {
        await quit();
        await trayQuit();
        expect(await nativeQuit(), isFalse);
        expect(steps, ['show window', 'show window', 'show window']);
        expect(work.asked, 1);
        await work.answer(quit: true);
        expect(steps.where((s) => s == 'native quit'), hasLength(1));
      });

      test('the window cannot be shown: no question, the app stays, and the '
          'next quit tries again', () async {
        windowShows = false;
        await quit();
        expect(steps, ['show window']);
        expect(work.asked, 0);
        windowShows = true;
        await quit();
        expect(work.asked, 1);
      });

      test('a question that fails is logged with its type only, and the next '
          'quit asks again', () async {
        work.askError = StateError('SECRET snippet text');
        await quit();
        expect(steps, ['show window']);
        expect(logs, ['Kusunga: quit question failed (StateError)']);
        work.askError = null;
        await quit();
        expect(work.asked, 2);
      });
    });
  }

  test('nothing unsaved: both ways quit as before, with no window and no '
      'question', () async {
    work.unsaved = false;
    expect(await nativeQuit(), isTrue);
    expect(steps, ['close history']);
    steps.clear();
    await trayQuit();
    expect(steps, ['stop tray', 'stop window', 'native quit']);
    expect(work.asked, 0);
  });

  test('a check that throws counts as clear on both ways', () async {
    work.checkError = StateError('SECRET snippet text');
    expect(await native('mayQuit'), isTrue);
    await trayQuit();
    expect(steps, _tornDown);
    expect(logs.join(), isNot(contains('SECRET')));
    expect(logs, everyElement(endsWith('(StateError)')));
  });

  test('the quit after Delete everything never asks, and neither does the '
      'native quit it starts', () async {
    await flow.quitNow();
    expect(await nativeQuit(), isTrue);
    expect(steps, _tornDown);
    expect(work.asked, 0);
  });

  test('once the history is closed a quit is never stopped: nothing can be '
      'saved any more', () async {
    quitError = PlatformException(code: 'nope');
    await flow.quitNow().catchError((Object _) {});
    expect(await nativeQuit(), isTrue);
    expect(work.asked, 0);
  });

  test('the edit was saved before the question could be asked: the quit goes '
      'on', () async {
    expect(await native('mayQuit'), isFalse);
    work.unsaved = false;
    await native('quitStopped');
    expect(work.asked, 0);
    expect(steps, _tornDown);
  });

  group('QuitGuard', () {
    test('only the registered work is asked; removing an older one keeps the '
        'newer', () async {
      final newer = _Work();
      guard
        ..register(newer)
        ..unregister(work);
      expect(guard.hasUnsavedChanges, isTrue);
      guard.unregister(newer);
      expect(guard.hasUnsavedChanges, isFalse);
      expect(await guard.ask(), isTrue, reason: 'nothing to lose');
    });
  });
}
