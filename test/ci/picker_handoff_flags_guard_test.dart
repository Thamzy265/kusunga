// W7 / E1 tester guards: the two flags that keep the picker's own
// deactivation (WA_INACTIVE, sent when the flow activates another window while
// the picker still shows) from being taken as a click outside, and the click
// outside itself. windows/runner/picker_bridge.cpp cannot run here, so this
// reads it. The paste and Esc hand-off rules themselves are tested in
// windows/runner/picker_handoff_model_test.cpp.
import 'package:flutter_test/flutter_test.dart';

import '../support/source_text.dart';

const _bridge = 'windows/runner/picker_bridge.cpp';
const _header = 'windows/runner/picker_bridge.h';

String _code(String path) => readSource(
  path,
).split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _squash(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

/// The body of the function whose signature contains [head].
String _body(String src, String head) {
  final at = src.indexOf(head);
  expect(at, greaterThanOrEqualTo(0), reason: 'no $head in $_bridge');
  final open = src.indexOf('{', at);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(open, i + 1);
  }
  fail('unbalanced braces after $head');
}

void main() {
  late String src;
  setUpAll(() => src = _code(_bridge));

  test('closing_ and pasting_ start false and have one setter each way', () {
    final header = _squash(_code(_header));
    expect(header, contains('bool pasting_ = false;'));
    expect(header, contains('bool closing_ = false;'));
    for (final flag in ['pasting_', 'closing_']) {
      expect('$flag = true;'.allMatches(src).length, 1, reason: '$flag = true');
      expect(
        '$flag = false;'.allMatches(src).length,
        1,
        reason:
            '$flag = false: a second reset (or a missing one) can leave '
            'the flag set, and every click outside is then ignored',
      );
    }
  });

  test('the flags are reset on every way out of ClosePicker and the flow', () {
    for (final c in [
      ('void PickerBridge::ClosePicker(', 'closing_'),
      ('std::string PickerBridge::RunPasteFlow(', 'pasting_'),
    ]) {
      final body = _squash(_body(src, c.$1));
      final set = body.indexOf('${c.$2} = true;');
      final reset = body.indexOf('${c.$2} = false;');
      expect(set, greaterThanOrEqualTo(0), reason: c.$1);
      expect(reset, greaterThan(set), reason: c.$1);
      // Nothing that can leave the function sits between the two.
      final between = body.substring(set, reset);
      for (final leave in ['return', 'throw', 'goto', 'co_return']) {
        expect(
          RegExp('\\b$leave\\b').hasMatch(between),
          isFalse,
          reason: '"$leave" between ${c.$2} = true and = false in ${c.$1}',
        );
      }
      // Any early return of the function is before the flag is set.
      final early = body.indexOf('return');
      if (early >= 0 && early < reset) {
        expect(early, lessThan(set), reason: '${c.$1} returns with the flag');
      }
    }
  });

  test('a click outside still dismisses the picker without activating', () {
    final wd = _squash(_body(src, 'void PickerBridge::WindowDeactivated('));
    // The three guards, and only those.
    expect(
      wd,
      contains('if (mode_ != Mode::kPicker || pasting_ || closing_) return;'),
    );
    // The history window returns as it was, nothing is activated, and Dart is
    // told.
    expect(
      wd,
      contains('LeavePicker(RestoreShowFor(manage_was_visible_, false));'),
    );
    expect(wd, contains('InvokeMethod("dismissed", nullptr)'));
    for (final call in [
      'SetForegroundWindow',
      'ShowWindow',
      'RunClose',
      'RunPaste',
      'activate',
    ]) {
      expect(wd, isNot(contains(call)), reason: 'WindowDeactivated: $call');
    }
    // It is reached only from WA_INACTIVE.
    expect(
      _squash(src),
      contains('if (LOWORD(wparam) == WA_INACTIVE) WindowDeactivated();'),
    );
    expect('WindowDeactivated();'.allMatches(src).length, 1);
  });

  test('the picker is hidden for a paste without activating Kusunga', () {
    expect(
      _squash(_body(src, 'void PickerBridge::HidePickerForPaste(')),
      contains('LeavePicker(RestoreShowFor(false, false));'),
    );
  });

  test('a paste leaves nothing behind for the next pick', () {
    final flow = _squash(_body(src, 'std::string PickerBridge::RunPasteFlow('));
    final run = flow.indexOf('kusunga::RunPaste(');
    final clearTarget = flow.indexOf('target_ = nullptr;');
    final unflag = flow.indexOf('pasting_ = false;');
    expect(run, greaterThanOrEqualTo(0));
    expect(clearTarget, greaterThan(run), reason: 'target_ not cleared');
    expect(unflag, greaterThan(run));
    // The picker opens only when no paste is running and none is open.
    expect(
      _squash(_body(src, 'void PickerBridge::BeginOpen(')),
      contains(
        'if (pasting_ || open_pending_ || mode_ == Mode::kPicker) return;',
      ),
    );
    // Esc forgets the window it gave the focus back to, too.
    final close = _squash(_body(src, 'void PickerBridge::ClosePicker('));
    expect(
      close.indexOf('target_ = nullptr;'),
      greaterThan(close.indexOf('closing_ = false;')),
    );
  });

  test('Esc and the paste activate the same way: restore, then foreground', () {
    // The Esc lambda and WinPastePlatform::Activate must do the same two
    // calls, in the same order, and nothing that hides or moves a window.
    final close = _squash(_body(src, 'void PickerBridge::ClosePicker('));
    final paste = _squash(
      _body(src, 'void Activate(uintptr_t window) override'),
    );
    for (final body in [close, paste]) {
      final restore = body.indexOf(
        'if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);',
      );
      final front = body.indexOf('::SetForegroundWindow(hwnd);');
      expect(restore, greaterThanOrEqualTo(0));
      expect(front, greaterThan(restore));
      expect(body, isNot(contains('SW_HIDE')));
      expect(body, isNot(contains('SetWindowPos')));
    }
  });
}
