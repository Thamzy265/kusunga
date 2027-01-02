// M1.11, tester. The picker and the toast are safe from Cmd+W only because
// AppKit turns the Close item off for a borderless window: nativeapi's hook on
// performClose: runs before AppKit's own closable check, so a Close that gets
// through hides them. These guard the ways that protection could be lost
// while the developer's tests still pass.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/window/window_service.dart';

import '../support/source_text.dart';

const _xib = 'macos/Runner/Base.lproj/MainMenu.xib';
const _picker = 'macos/Runner/PickerWindow.swift';

/// The runner's Swift files without their comment lines, by path.
Map<String, String> _runnerSwift() => {
  for (final file in Directory('macos/Runner').listSync(recursive: true))
    if (file is File && file.path.endsWith('.swift'))
      file.path.replaceAll('\\', '/'): readSource(file.path)
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n'),
};

/// The body of the function that starts with [signature] in [source].
String _body(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNot(-1), reason: signature);
  return source.substring(start, source.indexOf('\n  }', start));
}

class _Port implements WindowPort {
  final closes = StreamController<void>.broadcast();
  var hides = 0;

  @override
  Stream<void> get closeRequests => closes.stream;
  @override
  Future<void> init() async {}
  @override
  Future<void> show() async {}
  @override
  Future<void> hide() async => hides++;
  @override
  Future<void> dispose() async {}
}

void main() {
  test('Mac: no menu turns off automatic enabling, which would leave Close on '
      'for the borderless picker and toast', () {
    expect(readSource(_xib), isNot(contains('autoenablesItems="NO"')));
    for (final MapEntry(key: path, value: code) in _runnerSwift().entries) {
      expect(code, isNot(contains('autoenablesItems')), reason: path);
    }
  });

  test('Mac: Cmd+W belongs to one menu item only, so no other item takes it '
      'from Close', () {
    final items = RegExp(r'<menuItem [^>]*>(\s*<modifierMask [^>]*/>)?')
        .allMatches(readSource(_xib))
        .map((m) => m[0]!)
        .where((item) => RegExp('keyEquivalent="[wW]"').hasMatch(item));
    // A lower-case key with no modifierMask element is Cmd alone.
    final onCommandW = items.where(
      (item) =>
          item.contains('keyEquivalent="w"') && !item.contains('modifierMask'),
    );
    expect(onCommandW, hasLength(1));
    expect(onCommandW.single, contains('title="Close"'));
  });

  test('Mac: the runner neither overrides nor bypasses the check that turns '
      'Close off', () {
    final bypass = RegExp(
      r'func (validateMenuItem|validateUserInterfaceItem|performClose|'
      r'performKeyEquivalent)\b|\.performClose\(',
    );
    // The one exception (M1.15 F4): with an accent pending, the window does
    // the menu item itself, and only an item that AppKit has just checked.
    // PendingAccentKeyTests.swift shows that Close stays off when borderless.
    const window = 'macos/Runner/MainFlutterWindow.swift';
    const accents = 'macos/Runner/PendingAccentKeys.swift';
    const override =
        '  override func performKeyEquivalent(with event: NSEvent) -> Bool {\n'
        '    pendingAccentKeys.perform(event, in: firstResponder) || '
        'super.performKeyEquivalent(with: event)\n'
        '  }\n';
    const name = '#selector(NSWindow.performClose(_:))';
    final runner = _runnerSwift();
    expect(override.allMatches(runner[window]!), hasLength(1));
    expect(name.allMatches(runner[accents]!), hasLength(1));
    runner[window] = runner[window]!.replaceFirst(override, '');
    runner[accents] = runner[accents]!.replaceFirst(name, '');
    for (final MapEntry(key: path, value: code) in runner.entries) {
      expect(bypass.hasMatch(code), isFalse, reason: path);
    }
    final find = _body(runner[accents]!, 'static func item(');
    expect(
      find.indexOf('menu.update()'),
      inExclusiveRange(-1, find.indexOf('item.isEnabled')),
      reason: 'AppKit checks the item before it is found',
    );
    expect(
      'performActionForItem('.allMatches(runner[accents]!),
      hasLength(1),
      reason: 'only the item that was found is done',
    );
  });

  test('Mac: only the picker window changes the window style, and only to '
      'borderless or back to what it was', () {
    final changes = [
      for (final MapEntry(key: path, value: code) in _runnerSwift().entries)
        for (final m in RegExp(
          r'\.styleMask(\s*=\s*[^=\n].*|\.(insert|formUnion|update|remove|'
          r'subtract|toggle)\b.*)',
        ).allMatches(code))
          '${path.split('/').last}: ${m[1]!.trim()}',
    ];
    expect(changes, [
      'PickerWindow.swift: = s.styleMask',
      'PickerWindow.swift: = [.borderless]',
    ]);
  });

  test('Mac: the picker and the toast both take the borderless shape, and both '
      'ways out restore the saved one', () {
    final source = readSource(_picker);
    for (final enter in ['func enterPicker', 'func showToast']) {
      expect(_body(source, enter), contains('applySmallShape('), reason: enter);
    }
    for (final leave in ['func leavePicker', 'func hideToast']) {
      expect(_body(source, leave), contains('restoreSaved()'), reason: leave);
    }
  });

  test(
    'two quick close requests (Cmd+W twice) hide twice and throw nothing',
    () async {
      final port = _Port();
      final service = WindowService(port: port);
      await service.start();

      port.closes
        ..add(null)
        ..add(null);
      await Future<void>.delayed(Duration.zero);

      expect(port.hides, 2);
      await service.dispose();
      await port.closes.close();
    },
  );
}
