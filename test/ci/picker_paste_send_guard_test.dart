// W7 (third round) guards: the Windows calls behind the paste flow's last
// steps, which picker_policy_test.cpp's FakeDesktop assumes (rules 8 and 9):
// Ctrl+V goes in with its scan codes and SendInput's count comes back; the
// clipboard is checked free with a bare OpenClipboard; and Kusunga's own
// clipboard watcher can read the pick before the keys go out. The bridge only
// builds on Windows, so this reads it.
import 'package:flutter_test/flutter_test.dart';

import '../support/source_text.dart';

const _picker = 'windows/runner/picker_bridge.cpp';
const _pickerHeader = 'windows/runner/picker_bridge.h';
const _clipboard = 'windows/runner/clipboard_bridge.cpp';
const _clipboardHeader = 'windows/runner/clipboard_bridge.h';
const _window = 'windows/runner/flutter_window.cpp';

/// Source without line comments.
String _code(String path) => readSource(
  path,
).split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _squash(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

/// The body of the function whose signature contains [head], in [src] as
/// [_squash] leaves it (so a signature split over lines is still found).
String _body(String src, String head) {
  final at = src.indexOf(head);
  expect(at, greaterThanOrEqualTo(0), reason: 'no $head');
  final open = src.indexOf('{', at);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(open, i + 1);
  }
  fail('unbalanced braces after $head');
}

void _expectInOrder(String where, String body, List<String> parts) {
  var from = 0;
  for (final part in parts) {
    final at = body.indexOf(part, from);
    expect(
      at,
      greaterThanOrEqualTo(0),
      reason: 'no "$part" (in order) in $where',
    );
    from = at + part.length;
  }
}

void main() {
  late String picker;
  setUpAll(() => picker = _squash(_code(_picker)));

  test('Ctrl+V goes in with its virtual keys and scan codes, and SendInput '
      'says how many went in (FakeDesktop rule 8)', () {
    final send = _body(
      picker,
      'int SendKeys(const kusunga::KeyEvent* keys, int count, '
      'uint32_t* error) override',
    );
    _expectInOrder('SendKeys', send, [
      'input.type = INPUT_KEYBOARD;',
      'input.ki.wVk = static_cast<WORD>(keys[i].vk);',
      'input.ki.wScan = keys[i].scan;',
      'input.ki.dwFlags = keys[i].up ? KEYEVENTF_KEYUP : 0;',
      'const UINT sent = ::SendInput(static_cast<UINT>(count), inputs.data(), '
          'sizeof(INPUT));',
      'if (sent < static_cast<UINT>(count)) *error = ::GetLastError();',
      'return static_cast<int>(sent);',
    ]);
    // The virtual key stays what apps read: with KEYEVENTF_SCANCODE Windows
    // would ignore wVk and make the key from the scan code alone.
    expect(picker, isNot(contains('KEYEVENTF_SCANCODE')));
    expect(
      _body(picker, 'uint16_t ScanCode(uint32_t vk) override'),
      contains('::MapVirtualKeyW(vk, MAPVK_VK_TO_VSC)'),
    );
    // One way out for the keys, and the old fire-and-forget call is gone.
    expect('::SendInput('.allMatches(picker).length, 1);
    expect(picker, isNot(contains('void SendPaste()')));
  });

  test('the clipboard check opens and closes it, and reads or changes '
      'nothing (FakeDesktop rule 9)', () {
    final free = _body(picker, 'bool ClipboardFree(uint32_t* error) override');
    _expectInOrder('ClipboardFree', free, [
      'if (!::OpenClipboard(window_)) {',
      '*error = ::GetLastError();',
      'return false;',
      '::CloseClipboard();',
      'return true;',
    ]);
    for (final call in [
      'EmptyClipboard',
      'SetClipboardData',
      'GetClipboardData',
      'IsClipboardFormatAvailable',
    ]) {
      expect(free, isNot(contains(call)), reason: 'ClipboardFree uses $call');
    }
  });

  test('our own watcher reads the pick when the flow asks, and only then '
      '(FakeDesktop rule 9)', () {
    // The flow's call goes to the watcher the window gave the bridge.
    expect(
      _body(picker, 'bool ReadClipboardChange() override'),
      contains('return watcher_ != nullptr && watcher_->ReadChangeNow();'),
    );
    expect(
      _body(picker, 'std::string PickerBridge::RunPasteFlow('),
      contains(
        'WinPastePlatform platform(this, window_, format_own_, own_, '
        'skip_history, watcher_);',
      ),
    );
    final header = _squash(_code(_pickerHeader));
    expect(header, contains('ClipboardBridge* watcher_ = nullptr;'));
    expect(
      header,
      contains(
        'void SetClipboardWatcher(ClipboardBridge* watcher) '
        '{ watcher_ = watcher; }',
      ),
    );
    // The window wires the watcher in once both bridges exist, and the
    // picker bridge goes first on the way out, so the pointer never dangles.
    final window = _squash(_code(_window));
    final create = _body(window, 'bool FlutterWindow::OnCreate(');
    _expectInOrder('OnCreate', create, [
      'clipboard_bridge_ = std::make_unique<ClipboardBridge>(',
      'picker_bridge_ = std::make_unique<PickerBridge>(',
      'picker_bridge_->SetClipboardWatcher(clipboard_bridge_.get());',
    ]);
    _expectInOrder(
      'OnDestroy',
      _body(window, 'void FlutterWindow::OnDestroy('),
      ['picker_bridge_ = nullptr;', 'clipboard_bridge_ = nullptr;'],
    );
    // The watcher reads now only what WM_CLIPBOARDUPDATE would have it read
    // later: nothing while it is not listening, nothing already read. The
    // message that follows then finds the change read.
    final clipboard = _squash(_code(_clipboard));
    _expectInOrder(
      'ReadChangeNow',
      _body(clipboard, 'bool ClipboardBridge::ReadChangeNow('),
      [
        'if (!listening_) return false;',
        'const uint32_t sequence = ::GetClipboardSequenceNumber();',
        'if (!kusunga::IsNewCopy(last_sequence_, sequence)) return false;',
        'return OnClipboardUpdate();',
      ],
    );
    final clipboardHeader = _squash(_code(_clipboardHeader));
    expect(clipboardHeader, contains('bool ReadChangeNow();'));
    expect(clipboardHeader, contains('bool OnClipboardUpdate();'));
    // WM_CLIPBOARDUPDATE still reads through the same function.
    expect('OnClipboardUpdate();'.allMatches(clipboard).length, 2);
  });

  test('the watcher says it read only when it opened the clipboard, so the '
      'trace says -1 for a change it skipped unread (reviewer C1)', () {
    final clipboard = _squash(_code(_clipboard));
    final update = _body(clipboard, 'bool ClipboardBridge::OnClipboardUpdate(');
    final open = update.indexOf('OpenClipboardGuard guard;');
    expect(open, greaterThan(0), reason: 'no OpenClipboardGuard');
    final before = update.substring(0, open);
    final after = update.substring(open);
    // Nothing opened: no new change, Kusunga's own change (a snippet),
    // paused, or the clipboard stayed locked.
    _expectInOrder('OnClipboardUpdate, before the clipboard is open', before, [
      'if (!kusunga::IsNewCopy(last_sequence_, sequence)) return false;',
      'if (own_ && own_->Consume(sequence)) return false;',
      'if (step == kusunga::OpenStep::kPaused) return false;',
      'if (step == kusunga::OpenStep::kLocked) {',
      'Emit(std::move(e));',
      'return false;',
    ]);
    expect(before, isNot(contains('return true;')));
    // Once it is open, every way out says it read, whatever it found.
    expect(after, isNot(contains('return false;')));
    expect(after.trimRight(), endsWith('return true; }'));
    expect(RegExp(r'return;').hasMatch(update), isFalse);
  });
}
