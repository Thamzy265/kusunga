// W7 (third round) guards: the Windows paste trace. The bridge sends Dart what
// kusunga::RunPaste recorded, as [name, number] pairs and nothing else, once
// the flow is over; the flow records numbers about itself, never the text or
// a window. The bridge only builds on Windows, so this reads it.
import 'package:flutter_test/flutter_test.dart';

import '../support/source_text.dart';

const _picker = 'windows/runner/picker_bridge.cpp';
const _pickerHeader = 'windows/runner/picker_bridge.h';
const _policy = 'windows/runner/picker_policy.h';

/// Source without line comments, with all white space squashed to one space
/// (so a statement split over lines is still found).
String _code(String path) => readSource(path)
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n')
    .replaceAll(RegExp(r'\s+'), ' ');

/// The body of the function whose signature contains [head].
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
  test('the bridge runs the flow with a trace and sends it once the flow is '
      'over', () {
    final picker = _code(_picker);
    _expectInOrder(
      'RunPasteFlow',
      _body(picker, 'std::string PickerBridge::RunPasteFlow('),
      [
        'pasting_ = true;',
        'std::vector<kusunga::TraceEntry> trace;',
        'const kusunga::PasteResult result = kusunga::RunPaste( platform, '
            'text, reinterpret_cast<uintptr_t>(target_), post, &trace);',
        'target_ = nullptr;',
        'pasting_ = false;',
        // Dart logs the trace in debug builds only, so release and profile
        // builds (NDEBUG) don't send it (reviewer C4).
        '#ifndef NDEBUG SendPasteTrace(trace); #endif',
        'return kusunga::PasteResultName(result);',
      ],
    );
    expect('SendPasteTrace(trace);'.allMatches(picker).length, 1);
    final send = _body(picker, 'void PickerBridge::SendPasteTrace(');
    _expectInOrder('SendPasteTrace', send, [
      'EncodableList steps;',
      'for (const kusunga::TraceEntry& entry : trace) {',
      'steps.push_back(EncodableValue(EncodableList{ '
          'EncodableValue(kusunga::TraceStepName(entry.step)), '
          'EncodableValue(static_cast<int32_t>(entry.value))}));',
      'channel_->InvokeMethod( "pasteTrace", '
          'std::make_unique<EncodableValue>(std::move(steps)));',
    ]);
    // Nothing else goes in: no text, no window, no other value.
    for (final word in ['text', 'target_', 'HWND', 'std::string', 'watcher_']) {
      expect(send, isNot(contains(word)), reason: 'SendPasteTrace uses $word');
    }
    expect('"pasteTrace"'.allMatches(picker).length, 1);
    expect(
      _code(_pickerHeader),
      contains(
        'void SendPasteTrace(const std::vector<kusunga::TraceEntry>& trace);',
      ),
    );
  });

  test('only debug builds leave NDEBUG undefined: profile builds take the '
      "release flags (CMake's /DNDEBUG), and nothing undefines it "
      '(reviewer C4)', () {
    final cmake = _code('windows/CMakeLists.txt');
    expect(
      cmake,
      contains('set(CMAKE_CXX_FLAGS_PROFILE "\${CMAKE_CXX_FLAGS_RELEASE}")'),
    );
    expect(cmake, isNot(contains('set(CMAKE_CXX_FLAGS_RELEASE')));
    for (final path in [
      'windows/CMakeLists.txt',
      'windows/runner/CMakeLists.txt',
    ]) {
      expect(_code(path), isNot(contains('NDEBUG')), reason: path);
    }
  });

  test('every place that gives the size of a pick that pasted gives the one '
      'picker_policy_test.cpp pins: 16 to 18 trace lines (reviewer C4)', () {
    final figure = RegExp(r'(?:about )?\d+(?: to \d+)? (?:log |trace )?lines');
    final wrong = <String>[];
    for (final (path, anchor) in [
      ('lib/picker/picker_controller.dart', "Writes Windows' paste trace"),
      ('docs/PLAN.md', 'Windows paste trace in release builds'),
      ('docs/design/history-picker.md', 'A pick that pasted writes'),
      ('docs/design/history-picker.md', 'paste trace in release builds'),
    ]) {
      final text = readSource(path).replaceAll(RegExp(r'\s+'), ' ');
      final at = text.indexOf(anchor);
      expect(at, greaterThanOrEqualTo(0), reason: 'no "$anchor" in $path');
      final given = figure
          .firstMatch(text.substring(at, (at + 240).clamp(0, text.length)))
          ?.group(0);
      if (given != '16 to 18 trace lines') wrong.add('$path: $given');
    }
    expect(wrong, isEmpty);
  });

  test('the flow traces numbers about itself, never the text or a window', () {
    final flow = _body(_code(_policy), 'inline PasteResult RunPaste(');
    final steps = [
      for (final m in RegExp(
        r'AddStep\(trace, TraceStep::(\w+), (.*?)\);',
      ).allMatches(flow))
        (m.group(1)!, m.group(2)!),
    ];
    // Every step of TraceStep is there.
    expect({for (final (step, _) in steps) step}.length, 18);
    for (final (step, value) in steps) {
      expect(value, isNot(contains('text')), reason: step);
      // A window only ever as a yes or no.
      if (value.contains('target') || value.contains('focus')) {
        expect(value, endsWith('? 1 : 0'), reason: step);
      }
    }
    // Nothing else adds to the trace.
    expect('trace->'.allMatches(_code(_policy)).length, 1);
  });
}
