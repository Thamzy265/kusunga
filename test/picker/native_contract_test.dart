// Tester probes: the Dart side, the Swift side and the Windows C++ side must
// agree on key names, method names and answers. The Windows bridge is only
// compiled in CI, so a typo there would show up only on a PM's machine; these
// tests read the source files and compare.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/log/app_log.dart';
import 'package:kusunga/picker/picker_port.dart';
import 'package:kusunga/picker/shortcut.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  group('Mac key table (HotKeys.swift) against the Dart key list', () {
    final swift = read('macos/Runner/HotKeys.swift');
    final block = swift.substring(
      swift.indexOf('private static let codes'),
      swift.indexOf('static func keyCode'),
    );
    final entries = {
      for (final m in RegExp(r'"([a-z0-9]+)":\s*(\d+)').allMatches(block))
        m.group(1)!: int.parse(m.group(2)!),
    };

    test('exactly the keys Dart allows', () {
      expect(entries.keys.toSet(), PickerShortcut.allowedKeys);
    });

    test('no two keys share a code', () {
      expect(entries.values.toSet().length, entries.length);
    });

    test('US ANSI codes for the keys people pick most', () {
      // kVK_ANSI_V = 9, C = 8, K = 40, 1 = 18, 0 = 29, Space = 49, F1 = 122
      expect(entries['v'], 9);
      expect(entries['c'], 8);
      expect(entries['k'], 40);
      expect(entries['1'], 18);
      expect(entries['0'], 29);
      expect(entries['space'], 49);
      expect(entries['f1'], 122);
      expect(entries['f12'], 111);
    });
  });

  group('method names', () {
    final dart = read('lib/picker/channel_picker_port.dart');
    final sent = {
      for (final m in RegExp(r"_invoke<[^>]*>\(\s*'(\w+)'").allMatches(dart))
        m.group(1)!,
    };
    final swift = read('macos/Runner/PickerBridge.swift');
    final cpp = read('windows/runner/picker_bridge.cpp');

    test('Dart sends the ten methods we expect', () {
      expect(sent, {
        'registerShortcut',
        'unregisterShortcut',
        'openPicker',
        'closePicker',
        'paste',
        'showToast',
        'hideToast',
        'canPost',
        'permissionSnapshot',
        'requestPostAccess',
      });
    });

    for (final name in {
      'registerShortcut',
      'unregisterShortcut',
      'openPicker',
      'closePicker',
      'paste',
      'showToast',
      'hideToast',
      'canPost',
      'permissionSnapshot',
      'requestPostAccess',
    }) {
      test('Mac handles $name', () => expect(swift, contains('case "$name"')));
      test('Windows handles $name', () => expect(cpp, contains('"$name"')));
    }

    test('both sides send shortcutPressed and dismissed', () {
      for (final src in [swift, cpp]) {
        expect(src, contains('"shortcutPressed"'));
        expect(src, contains('"dismissed"'));
      }
    });
  });

  group('paste answers', () {
    final dartNames = {for (final o in PasteOutcome.values) o.name};
    final swift = read('macos/Runner/PasteFlow.swift');
    final cpp = read('windows/runner/picker_policy.h');

    test('every Mac answer is a name Dart understands', () {
      final enumBlock = RegExp(
        r'enum PasteResult: String(?:, CaseIterable)? \{([^}]*)\}',
      ).firstMatch(swift)!.group(1)!;
      final names = RegExp(
        r'case (\w+)',
      ).allMatches(enumBlock).map((m) => m.group(1)!);
      for (final n in names) {
        expect(dartNames, contains(n));
      }
    });

    test('every Windows answer string is a name Dart understands', () {
      final block = cpp.substring(cpp.indexOf('PasteResultName'));
      final names = RegExp(
        r'return "(\w+)";',
      ).allMatches(block).map((m) => m.group(1)!);
      expect(names, isNotEmpty);
      for (final n in names) {
        expect(dartNames, contains(n));
      }
    });
  });

  group('the paste trace (Windows, W7)', () {
    final policy = read('windows/runner/picker_policy.h');
    final bridge = read('windows/runner/picker_bridge.cpp');
    final dartPort = read('lib/picker/channel_picker_port.dart');

    test('every step name Windows sends is a Dart log code, and back', () {
      final names = [
        for (final m in RegExp(r'return "(pasteTrace\w+)";').allMatches(policy))
          m.group(1)!,
      ];
      final dart = {
        for (final c in LogCode.values)
          if (c.name.startsWith('pasteTrace')) c.name,
      };
      expect(names.toSet(), dart);
      expect(names.length, names.toSet().length, reason: 'a name twice');
      // One name for each step the flow has.
      final steps = RegExp(
        r'enum class TraceStep \{([^}]*)\}',
      ).firstMatch(policy)!.group(1)!;
      expect(
        RegExp(r'^\s*k\w+,', multiLine: true).allMatches(steps).length,
        names.length,
      );
    });

    test('Windows sends it, Dart handles it, and only Windows sends it', () {
      expect(bridge, contains('"pasteTrace"'));
      expect(dartPort, contains("case 'pasteTrace':"));
      expect(
        read('macos/Runner/PickerBridge.swift'),
        isNot(contains('pasteTrace')),
      );
    });
  });

  group('the paste marker', () {
    test(
      'Mac and Windows write the same marker name the design note gives',
      () {
        final mac =
            read('macos/Runner/ClipboardWatcher.swift') +
            read('macos/Runner/ClipboardBridge.swift');
        expect(mac, contains('com.wnasoni.kusunga.self'));
        final win =
            read('windows/runner/clipboard_policy.h') +
            read('windows/runner/clipboard_bridge.cpp');
        expect(win, contains('com.wnasoni.kusunga.self'));
      },
    );
  });

  group('snippets skip history by own change number (D1)', () {
    final swiftPicker = read('macos/Runner/PickerBridge.swift');
    final swiftClip = read('macos/Runner/ClipboardBridge.swift');
    final swiftWatch = read('macos/Runner/ClipboardWatcher.swift');
    final cppPicker = read('windows/runner/picker_bridge.cpp');
    final cppClip = read('windows/runner/clipboard_bridge.cpp');
    final dartPort = read('lib/picker/channel_picker_port.dart');
    final dartClip = read('lib/clipboard/channel_clipboard_source.dart');

    test('paste sends skipHistory and both sides read it', () {
      expect(dartPort, contains("'skipHistory'"));
      expect(swiftPicker, contains('args?["skipHistory"]'));
      expect(cppPicker, contains('"skipHistory"'));
    });

    test('writeOwn is sent by Dart and handled on both sides', () {
      expect(dartClip, contains("'writeOwn'"));
      expect(swiftClip, contains('"writeOwn"'));
      expect(cppClip, contains('"writeOwn"'));
    });

    test('the watchers skip by the recorded number, not by the marker', () {
      expect(swiftWatch, contains('ownChanges?.consume(count)'));
      expect(cppClip, contains('own_->Consume(sequence)'));
      // The marker only sets the "own" flag; it never returns early.
      final send = swiftWatch.substring(
        swiftWatch.indexOf('private func send'),
      );
      expect(send, isNot(contains('return')));
      expect(
        swiftClip,
        contains('ownChanges: OwnClipboardChanges.shared'),
        reason: 'the real watcher uses the shared record',
      );
    });

    test('Windows records the number right after CloseClipboard', () {
      final write = cppClip.substring(
        cppClip.indexOf('bool WriteClipboardText('),
        cppClip.indexOf('ClipboardBridge::ClipboardBridge('),
      );
      final close = write.indexOf('::CloseClipboard();');
      final record = write.indexOf(
        'own->EndWrite(::GetClipboardSequenceNumber())',
      );
      expect(close, greaterThan(0));
      expect(record, greaterThan(close));
      expect(write.indexOf('own->BeginWrite()'), lessThan(close));
    });
  });
}
