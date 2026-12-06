// W5 tester guards: windows/runner/picker_bridge.cpp must reach the history
// window's restore only through kusunga::RunRestore, from every way out of
// the picker and the toast, with the Win32 calls the policy test's pretend
// window assumes. The C++ policy tests (picker_restore_edge_test.cpp) cannot
// run the bridge, so this reads it.
import 'package:flutter_test/flutter_test.dart';

import '../support/source_text.dart';

const _bridge = 'windows/runner/picker_bridge.cpp';

/// Source without line comments.
String _code() => readSource(
  _bridge,
).split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

/// The body of the function or method whose signature contains [head]: from
/// the first '{' after it to the matching '}'.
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

String _squash(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

/// [first] and [then] are both in [body] (of [where]), [first] before [then].
/// (indexOf is -1 for a missing text, and -1 is before everything.)
void _expectInOrder(String where, String body, String first, String then) {
  final a = body.indexOf(first);
  final b = body.indexOf(then);
  expect(a, greaterThanOrEqualTo(0), reason: 'no "$first" in $where');
  expect(b, greaterThanOrEqualTo(0), reason: 'no "$then" in $where');
  expect(a, lessThan(b), reason: '"$first" is not before "$then" in $where');
}

void main() {
  late String src;
  setUpAll(() => src = _code());

  test('RestoreWindow only runs RunRestore with DecideRestoreShow', () {
    final body = _squash(_body(src, 'void PickerBridge::RestoreWindow('));
    expect(body, contains('if (!saved_) return;'));
    expect(body, contains('saved_ = false;'));
    expect(
      body,
      contains(
        'kusunga::RunRestore(platform, '
        'static_cast<uintptr_t>(saved_style_), show);',
      ),
    );
    // The show comes from RestoreShowFor, the bridge's one DecideRestoreShow
    // with the saved state: Esc decides once and gives the same answer to
    // RunClose and to the restore (reviewer L4).
    expect(
      _squash(_body(src, 'kusunga::RestoreShow PickerBridge::RestoreShowFor(')),
      contains(
        'return kusunga::DecideRestoreShow(saved_visible_, saved_minimised_, '
        'show_manage, activate, saved_maximised_);',
      ),
    );
    expect('DecideRestoreShow('.allMatches(src).length, 1);
    // No Win32 call of its own: any would run outside the hide-first order.
    for (final call in [
      'SetWindowLongPtr',
      'SetWindowPos',
      'ShowWindow',
      'SetForegroundWindow',
    ]) {
      expect(body, isNot(contains(call)), reason: 'RestoreWindow calls $call');
    }
  });

  test('RunRestore is called from RestoreWindow only', () {
    expect('kusunga::RunRestore('.allMatches(src).length, 1);
    // The definition, LeavePicker and HideToast; a new caller needs a test.
    expect('RestoreWindow('.allMatches(src).length, 3);
  });

  test('every way out of the picker or the toast ends in RestoreWindow', () {
    final leave = _squash(_body(src, 'void PickerBridge::LeavePicker('));
    expect(leave, contains('if (mode_ != Mode::kPicker) return;'));
    // The mode is already normal when the restore hides the window, so the
    // WA_INACTIVE the hide causes finds nothing to dismiss.
    _expectInOrder(
      'LeavePicker',
      leave,
      'mode_ = Mode::kNormal;',
      'RestoreWindow(show);',
    );
    final hideToast = _squash(_body(src, 'void PickerBridge::HideToast('));
    expect(hideToast, contains('if (mode_ != Mode::kToast) return;'));
    _expectInOrder(
      'HideToast',
      hideToast,
      'mode_ = Mode::kNormal;',
      'RestoreWindow(RestoreShowFor(false, false));',
    );
    // Pick and paste: the paste flow hides the picker through LeavePicker.
    expect(
      _squash(_body(src, 'void PickerBridge::HidePickerForPaste(')),
      contains('LeavePicker(RestoreShowFor(false, false));'),
    );
    expect(
      _squash(_body(src, 'void HidePicker() override')),
      contains('bridge_->HidePickerForPaste();'),
    );
    // Esc: the plan decides.
    final close = _squash(_body(src, 'void PickerBridge::ClosePicker('));
    expect(
      close,
      contains('kusunga::PlanClose(manage_was_visible_, has_target)'),
    );
    expect(
      close,
      contains('RestoreShowFor(plan.show_manage, plan.activate_kusunga);'),
    );
    expect(close, contains('LeavePicker(show);'));
    // Click outside: the history window returns as it was, not activated, and
    // only when the picker was not pasting or closing (both activate the
    // window the user was in while the picker still shows, W7 and E1).
    final deactivated = _squash(
      _body(src, 'void PickerBridge::WindowDeactivated('),
    );
    expect(
      deactivated,
      contains('if (mode_ != Mode::kPicker || pasting_ || closing_) return;'),
    );
    expect(
      deactivated,
      contains('LeavePicker(RestoreShowFor(manage_was_visible_, false));'),
    );
    // The window message and the channel calls reach them.
    expect(
      _squash(src),
      contains('if (LOWORD(wparam) == WA_INACTIVE) WindowDeactivated();'),
    );
    expect(src, contains('method == "closePicker"'));
    expect(src, contains('method == "hideToast"'));
  });

  test('the Windows calls match the pretend window of the policy tests', () {
    final plat = _body(src, 'class WinRestorePlatform');
    final style = _squash(_body(plat, 'uintptr_t Style() override'));
    expect(style, contains('GetWindowLongPtr(window_, GWL_STYLE)'));
    // Style first, then the saved extended style.
    final setStyles = _squash(_body(plat, 'void SetStyles('));
    expect(
      setStyles.indexOf('SetWindowLongPtr(window_, GWL_STYLE'),
      allOf(
        greaterThanOrEqualTo(0),
        lessThan(setStyles.indexOf('GWL_EXSTYLE, ex_style_')),
      ),
    );
    expect(setStyles, isNot(contains('ShowWindow')));
    expect(setStyles, isNot(contains('SetWindowPos')));
    // Moving never shows, hides or activates.
    final move = _squash(_body(plat, 'void MoveToSaved('));
    expect(
      move,
      contains(
        'SetWindowPos(window_, HWND_NOTOPMOST, rect_.left, rect_.top, rect_.Width(), rect_.Height(), SWP_NOACTIVATE | SWP_FRAMECHANGED);',
      ),
    );
    expect(move, isNot(contains('SWP_SHOWWINDOW')));
    expect(move, isNot(contains('SWP_HIDEWINDOW')));
    // Each show command maps to its own Win32 command.
    final show = _squash(_body(plat, 'void Show('));
    const cases = {
      'kHide': 'ShowWindow(window_, SW_HIDE);',
      'kMinimizedNoActivate': 'ShowWindow(window_, SW_SHOWMINNOACTIVE);',
      'kShowNoActivate': 'ShowWindow(window_, SW_SHOWNOACTIVATE);',
      'kShowActivate':
          'ShowWindow(window_, SW_SHOW); ::SetForegroundWindow(window_);',
      'kShowMaximizedActivate':
          'ShowWindow(window_, SW_SHOWMAXIMIZED); ::SetForegroundWindow(window_);',
    };
    for (final e in cases.entries) {
      expect(
        show,
        contains('case kusunga::RestoreShow::${e.key}: ::${e.value} break;'),
        reason: e.key,
      );
    }
    // The saved extended style and rectangle are what the platform was given.
    expect(
      _squash(src),
      contains(
        'WinRestorePlatform platform(window_, saved_ex_style_, saved_rect_);',
      ),
    );
  });

  test(
    'the small shape is put on screen by SetWindowPos, so its bit is set',
    () {
      final small = _squash(_body(src, 'void PickerBridge::ApplySmallShape('));
      expect(small, contains('SWP_FRAMECHANGED | SWP_SHOWWINDOW'));
      // The style written before it never carries WS_VISIBLE of its own making:
      // it comes from the saved style (what the model's SmallShape assumes).
      expect(
        small,
        contains('StyleForRestore(static_cast<uintptr_t>(saved_style_))'),
      );
    },
  );

  // W7: kusunga::RunPaste activates the remembered window while the picker is
  // still the foreground window, hides the picker after that, and sends
  // Ctrl+V only once the window is in front with its keyboard focus back. The
  // policy tests (picker_policy_test.cpp, FakeDesktop) assume these Windows
  // calls.
  test('the paste flow keeps the hand-off the policy tests assume (W7)', () {
    // The flow runs as one piece with pasting_ set: the activation sends the
    // still-showing picker WA_INACTIVE, which must not dismiss it.
    final flow = _squash(_body(src, 'std::string PickerBridge::RunPasteFlow('));
    _expectInOrder(
      'RunPasteFlow',
      flow,
      'pasting_ = true;',
      'kusunga::RunPaste(',
    );
    _expectInOrder(
      'RunPasteFlow',
      flow,
      'kusunga::RunPaste(',
      'pasting_ = false;',
    );
    expect('kusunga::RunPaste('.allMatches(src).length, 1);
    // Activate only activates: it never hides, moves or restores the picker.
    // It tells the flow whether Windows took the call (for the paste trace).
    final activate = _squash(
      _body(src, 'bool Activate(uintptr_t window) override'),
    );
    expect(activate, contains('::SetForegroundWindow(hwnd);'));
    expect(
      activate,
      contains('const BOOL accepted = ::SetForegroundWindow(hwnd);'),
    );
    expect(activate, contains('return accepted != FALSE;'));
    for (final call in ['bridge_', 'window_', 'SW_HIDE', 'SetWindowPos']) {
      expect(activate, isNot(contains(call)), reason: 'Activate uses $call');
    }
    // The focus check reads the foreground thread (GetGUIThreadInfo with
    // idThread 0): its active window and the window with the keyboard focus,
    // as they are. The flow compares them with the window it waits for
    // (picker_policy.h, LookAtFocus). Never the thread
    // GetWindowThreadProcessId names: for a console window in the Windows
    // Console Host that is the console's client (cmd, PowerShell), which has
    // no input queue, so a paste into a classic console never saw the focus
    // (reviewer M1; FakeDesktop's rule 6).
    final focus = _squash(
      _body(
        src,
        'bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override',
      ),
    );
    _expectInOrder(
      'ForegroundFocus',
      focus,
      'info.cbSize = static_cast<DWORD>(sizeof(info));',
      'if (!::GetGUIThreadInfo(0, &info)) return false;',
    );
    expect(
      focus,
      contains('*active = reinterpret_cast<uintptr_t>(info.hwndActive);'),
    );
    expect(
      focus,
      contains('*focus = reinterpret_cast<uintptr_t>(info.hwndFocus);'),
    );
    expect(focus, isNot(contains('GetWindowThreadProcessId')));
    expect('GetGUIThreadInfo('.allMatches(src).length, 1);
    // The old yes/no check is gone: the flow needs the focus window itself,
    // to see it move (W7, a focus that comes back to the frame first).
    expect(src, isNot(contains('HasKeyboardFocus')));
    // "In front" is GetForegroundWindow, nothing else.
    expect(
      _squash(_body(src, 'uintptr_t Foreground() override')),
      contains('return reinterpret_cast<uintptr_t>(::GetForegroundWindow());'),
    );
  });

  // E1: Esc gives the focus back in the order kusunga::RunClose decides (the
  // window the user was in first when the picker goes off the screen). The
  // policy tests (picker_policy_test.cpp, FakeDesktop) assume these calls.
  test('Esc hands the focus back through RunClose (E1)', () {
    final close = _squash(_body(src, 'void PickerBridge::ClosePicker('));
    // The whole hand-off runs with closing_ set: activating the window first
    // sends the still-showing picker WA_INACTIVE, which must not dismiss it.
    _expectInOrder(
      'ClosePicker',
      close,
      'closing_ = true;',
      'kusunga::RunClose(',
    );
    _expectInOrder(
      'ClosePicker',
      close,
      'kusunga::RunClose(',
      'closing_ = false;',
    );
    expect('kusunga::RunClose('.allMatches(src).length, 1);
    // RunClose is told how the history window comes back, and the restore
    // gets that same answer: Esc decides once, with the plan's values
    // (reviewer L4).
    expect(
      close,
      contains(
        'const kusunga::RestoreShow show = '
        'RestoreShowFor(plan.show_manage, plan.activate_kusunga);',
      ),
    );
    expect('RestoreShowFor('.allMatches(close).length, 1);
    expect(close, matches(RegExp(r'kusunga::RunClose\( ?show,')));
    expect(close, contains('[this, show] { LeavePicker(show); }'));
    expect(
      close,
      contains(
        'plan.reactivate_target ? reinterpret_cast<uintptr_t>(previous) '
        ': uintptr_t{0}',
      ),
    );
    // The window the user was in is brought back by RunClose only, and the
    // picker is put away through LeavePicker only.
    expect(close, contains('::SetForegroundWindow(hwnd);'));
    expect(
      close,
      contains('if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);'),
    );
    expect(close, isNot(contains('SetForegroundWindow(previous)')));
    expect('LeavePicker('.allMatches(close).length, 1);
  });

  test(
    'the style is written back only by RestorePlatform and ApplySmallShape',
    () {
      final all = RegExp(
        r'SetWindowLongPtr\([^;]*GWL_STYLE[^;]*;',
      ).allMatches(src);
      expect(
        all.length,
        2,
        reason: 'a third writer of GWL_STYLE needs W5 care',
      );
    },
  );
}
