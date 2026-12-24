// M1.11: Cmd+W on a Mac is the standard Close action (performClose:), which
// nativeapi cancels and reports like a click on the red button, so the window
// hides. The picker and the toast are the same window made borderless; AppKit
// turns Close off for such a window, which is what keeps Cmd+W away from them
// (nativeapi's hook on performClose: would otherwise hide them too).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

const _xib = 'macos/Runner/Base.lproj/MainMenu.xib';
const _picker = 'macos/Runner/PickerWindow.swift';

void main() {
  test('Mac: the Window menu has Close on Cmd+W, sent as performClose: to the '
      'front window', () {
    final xib = _read(_xib);
    expect('selector="performClose:"'.allMatches(xib).length, 1);

    final start = xib.indexOf('systemMenu="window"');
    final menu = xib.substring(start, xib.indexOf('</menu>', start));
    final item = RegExp(
      r'<menuItem title="Close" keyEquivalent="w" id="[^"]+">\s*'
      r'<connections>\s*'
      r'<action selector="performClose:" target="-1" id="[^"]+"/>\s*'
      r'</connections>\s*'
      r'</menuItem>',
    );
    // No modifierMask element: the default is Cmd alone.
    expect(item.hasMatch(menu), isTrue);
  });

  test('Mac: the history window is closable and the picker and toast shape is '
      'not', () {
    final window = _read(_xib);
    expect(
      window,
      contains(
        '<windowStyleMask key="styleMask" titled="YES" '
        'closable="YES"',
      ),
    );

    final picker = _read(_picker);
    final start = picker.indexOf('func applySmallShape');
    final shape = picker.substring(start, picker.indexOf('\n  }', start));
    expect(shape, contains('window.styleMask = [.borderless]'));
  });
}
