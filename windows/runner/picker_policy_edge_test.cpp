// Tester probes for picker_policy.h (M1.3): the focus and modifier time
// limits to the millisecond, a window that disappears or is stolen at each
// step, every damaged key name, and placement on odd screens. Builds anywhere
// (see tool/test_windows_policy.sh).
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "picker_policy.h"

using namespace kusunga;

static int failures = 0;
#define CHECK(cond)                                         \
  do {                                                      \
    if (!(cond)) {                                          \
      std::printf("FAILED line %d: %s\n", __LINE__, #cond); \
      failures++;                                           \
    }                                                       \
  } while (0)

// A pretend Windows. Time moves only when the flow sleeps, and the foreground
// can change at chosen moments, including the moment a call is made.
class Fake : public PastePlatform {
 public:
  std::vector<std::string> log;
  int now = 0;
  uintptr_t foreground = 100;  // the picker
  bool usable = true;
  int target_front_at = 20;     // absolute ms; -1 never
  int steal_after_calls = -1;   // after this many Foreground() calls, 300 wins
  int calls = 0;
  int gone_at = -1;             // the window is destroyed at this time
  int modifiers_until_ms = -1;
  // Alt or Shift pressed, and held, from this time on (reviewer R2).
  int modifier_pressed_at = -1;
  // NowMs is GetTickCount64's low 31 bits in picker_bridge.cpp, which wrap to
  // 0 every 24.8 days. The clock starts this far along.
  uint32_t clock_offset = 0;
  // A wait that never ended: after 100 s the window comes to the front and
  // the keys come up, so the test ends and says so.
  bool hung = false;
  // SendInput answers [answer] events in, whatever it was given (otherwise
  // all of them).
  bool fixed_answer = false;
  int answer = 0;
  int send_calls = 0;
  // Another window has the clipboard open until then (absolute ms).
  int clipboard_busy_until = -1;
  uint32_t own = kMediumRid;
  uint32_t target = kMediumRid;
  std::string written;

  bool WriteClipboard(const std::string& t) override {
    written = t;
    log.push_back("write");
    return true;
  }
  void HidePicker() override { log.push_back("hide"); }
  bool IsUsableTarget(uintptr_t) override { return usable; }
  bool Activate(uintptr_t) override {
    log.push_back("activate");
    return true;
  }
  uintptr_t Foreground() override {
    calls++;
    if (steal_after_calls >= 0 && calls > steal_after_calls) {
      foreground = 300;
    } else if (gone_at >= 0 && now >= gone_at) {
      foreground = 0;
    } else if (target_front_at >= 0 && now >= target_front_at) {
      foreground = 200;
    }
    return foreground;
  }
  // The focus comes back with the activation here, on the window itself
  // (picker_policy_test.cpp's FakeDesktop tests a late focus, W7). It reads
  // the foreground Foreground() last worked out, so the calls Foreground()
  // counts stay the flow's own.
  bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override {
    *active = foreground;
    *focus = foreground;
    return true;
  }
  uint32_t OwnIntegrity() override { return own; }
  uint32_t TargetIntegrity(uintptr_t) override { return target; }
  bool ModifiersDown() override {
    return (modifiers_until_ms >= 0 && now < modifiers_until_ms) ||
           (modifier_pressed_at >= 0 && now >= modifier_pressed_at);
  }
  bool ReadClipboardChange() override {
    log.push_back("read");
    return true;
  }
  bool ClipboardFree(uint32_t* error) override {
    if (clipboard_busy_until >= 0 && now < clipboard_busy_until) {
      *error = 5;  // ERROR_ACCESS_DENIED
      return false;
    }
    return true;
  }
  uint16_t ScanCode(uint32_t) override { return 0; }
  int SendKeys(const KeyEvent*, int count, uint32_t*) override {
    log.push_back("send@" + std::to_string(now));
    send_calls++;
    return fixed_answer ? answer : count;
  }
  void Sleep(int ms) override {
    now += ms;
    if (now > 100000 && !hung) {
      hung = true;
      target_front_at = now;
      steal_after_calls = -1;
      gone_at = -1;
      modifiers_until_ms = -1;
      modifier_pressed_at = -1;
    }
  }
  int NowMs() override {
    return static_cast<int>((static_cast<uint32_t>(now) + clock_offset) &
                            0x7FFFFFFFu);
  }
  bool Sent() const {
    for (const auto& l : log)
      if (l.rfind("send", 0) == 0) return true;
    return false;
  }
  int SentAt() const {
    for (const auto& l : log)
      if (l.rfind("send", 0) == 0) return std::atoi(l.c_str() + 5);
    return -1;
  }
};

int main() {
  // ---- focus confirmation at the limit: 499, 500, 501 ms ----
  // In front with its focus by 500 ms, then the same focus for kFocusSettleMs
  // (W7, third round): sent once it has held, counted from the first poll
  // (every 10 ms) that saw it.
  for (int d : {0, 1, 499, 500}) {
    Fake p;
    p.target_front_at = d;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() == (d + kPollMs - 1) / kPollMs * kPollMs + kFocusSettleMs);
  }
  for (int d : {501, 502, 510, 1000}) {
    Fake p;
    p.target_front_at = d;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
    CHECK(p.now == kFocusTimeoutMs);
    CHECK(p.written == "x");  // still on the clipboard
  }

  // ---- focus stolen at every look before the send ----
  // Foreground() is asked once per poll: 3 times until the window is in front
  // (0, 10 and 20 ms), 10 more while its focus holds still (to 120 ms), then
  // once right before sending. A thief that arrives at any of those 14 looks
  // stops the keystroke; one that comes after the last look is too late to
  // matter.
  for (int after = 0; after < 16; after++) {
    Fake p;
    p.target_front_at = 20;
    p.steal_after_calls = after;
    const PasteResult r = RunPaste(p, "x", 200, true);
    if (after >= 14) {
      CHECK(r == PasteResult::kPasted && p.SentAt() == 20 + kFocusSettleMs);
    } else {
      CHECK(r == PasteResult::kFocusTimeout);
      CHECK(!p.Sent());
    }
  }
  {  // stolen after the focus held still, while the modifiers are held
    Fake p;
    p.modifiers_until_ms = 200;
    p.steal_after_calls = 13;  // the 14th look is the one before sending
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent() && p.now == 200);
  }

  // ---- the target quits at each point ----
  {  // before activation
    Fake p;
    p.usable = false;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kTargetGone);
    CHECK(!p.Sent());
  }
  {  // right after activation: the window is gone, foreground is nothing
    Fake p;
    p.gone_at = 0;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
  }
  {  // while the modifier keys are being waited for (the focus held still
     // from 20 to 120 ms)
    Fake p;
    p.modifiers_until_ms = 200;
    p.gone_at = 150;
    CHECK(RunPaste(p, "x", 200, true) != PasteResult::kPasted);
    CHECK(!p.Sent());
  }

  // ---- modifier wait boundaries ----
  // The 300 ms start once the focus has held still: in front at 0 ms, still
  // at kFocusSettleMs.
  for (int until : {0, 1, 299, 300}) {
    Fake p;
    p.target_front_at = 0;
    p.modifiers_until_ms = kFocusSettleMs + until;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() >= kFocusSettleMs + until);
    CHECK(p.SentAt() <= kFocusSettleMs + 300 + 10);
  }
  {  // 1 ms too late: copy only, at the end of the 300 ms
    Fake p;
    p.target_front_at = 0;
    p.modifiers_until_ms = kFocusSettleMs + 301;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!p.Sent() && p.now == kFocusSettleMs + kModifierTimeoutMs);
  }

  // ---- the millisecond clock wraps during a wait ----
  // Each wait measures across the wrap and ends on time. A wait that took
  // NowMs() - start as it came would see a huge negative time after the wrap
  // and never end while its condition stayed false.
  {
    Fake never;  // the window never comes: the clock wraps 51 ms in
    never.clock_offset = 0x7FFFFFFFu - 50;
    never.target_front_at = -1;
    CHECK(RunPaste(never, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!never.hung && never.now == kFocusTimeoutMs);
    Fake comes;  // in front at 20 ms; the clock wraps while it holds still
    comes.clock_offset = 0x7FFFFFFFu - 50;
    CHECK(RunPaste(comes, "x", 200, true) == PasteResult::kPasted);
    CHECK(!comes.hung && comes.SentAt() == 20 + kFocusSettleMs);
    Fake held;  // Ctrl held for ever; the clock wraps during the 300 ms
    held.clock_offset = 0x7FFFFFFFu - 200;
    held.modifiers_until_ms = INT32_MAX;
    CHECK(RunPaste(held, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!held.hung && !held.Sent());
    CHECK(held.now == 20 + kFocusSettleMs + kModifierTimeoutMs);
  }

  // ---- what SendInput answers ----
  // Both key-downs in: pasted. Fewer: copy only. A second call goes out only
  // to release keys that went down and not up. An answer SendInput cannot
  // give (below 0, above the count) is read as none in, or all in.
  for (int answer : {-5, 0, 1, 2, 3, 4, 5, 1000}) {
    Fake p;
    p.fixed_answer = true;
    p.answer = answer;
    const PasteResult r = RunPaste(p, "x", 200, true);
    CHECK(r == (answer >= 2 ? PasteResult::kPasted : PasteResult::kCopyOnly));
    const bool owed = answer >= 1 && answer <= 3;
    CHECK(p.send_calls == (owed ? 2 : 1));
  }

  // ---- the clipboard wait at its limit: free by 200 ms, or 1 ms late ----
  // It starts once the focus has held still and the modifiers are up: here
  // at 120 ms.
  for (int busy : {0, 1, 199, 200}) {
    Fake p;
    p.clipboard_busy_until = 20 + kFocusSettleMs + busy;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() >= 20 + kFocusSettleMs + busy);
    CHECK(p.SentAt() <= 20 + kFocusSettleMs + kClipboardTimeoutMs);
  }
  {
    Fake p;
    p.clipboard_busy_until = 20 + kFocusSettleMs + kClipboardTimeoutMs + 1;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!p.Sent() && p.now == 20 + kFocusSettleMs + kClipboardTimeoutMs);
  }
  {  // the window is stolen while the clipboard is waited for
    Fake p;
    p.clipboard_busy_until = 200;
    p.steal_after_calls = 13;  // the 14th look is the one before sending
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent() && p.now == 200);
  }

  // ---- reviewer R2: Alt or Shift pressed after the modifier wait ----
  // The keys are up at the wait (120 ms); the clipboard is free at 200 ms,
  // and the last look before sending checks the keys again. Down by then:
  // copy only, no keys, pasteTraceFocusState 7. Pressed after it: too late
  // to matter.
  for (int at : {121, 150, 199, 200, 201}) {
    Fake p;
    p.clipboard_busy_until = 200;
    p.modifier_pressed_at = at;
    std::vector<TraceEntry> trace;
    const PasteResult r = RunPaste(p, "x", 200, true, &trace);
    int state = -1;
    for (const TraceEntry& e : trace) {
      if (e.step == TraceStep::kFocusState) state = e.value;
    }
    if (at <= 200) {
      CHECK(r == PasteResult::kCopyOnly);
      CHECK(!p.Sent() && p.now == 200);
      CHECK(state == 7);
    } else {
      CHECK(r == PasteResult::kPasted);
      CHECK(p.SentAt() == 200 && state == 0);
    }
  }

  // ---- administrator checks never send, whatever the timing ----
  for (uint32_t level : {kHighRid, kSystemRid, 0x3001u, 0x5000u}) {
    Fake p;
    p.target = level;
    p.modifiers_until_ms = 50;
    PasteResult r = RunPaste(p, "x", 200, true);
    CHECK(r == PasteResult::kTargetElevated);
    CHECK(!p.Sent());
  }
  {  // we run as administrator ourselves and the target is a normal app
    Fake p;
    p.own = kHighRid;
    p.target = kMediumRid;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
  }
  {  // integrity unknown on either side: copy only, never send
    Fake a;
    a.own = 0;
    CHECK(RunPaste(a, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!a.Sent());
    Fake b;
    b.target = 0;
    CHECK(RunPaste(b, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!b.Sent());
  }
  {  // copy-only mode never reaches the integrity check or the keystroke
    Fake p;
    p.target = kSystemRid;
    CHECK(RunPaste(p, "x", 200, false) == PasteResult::kCopyOnly);
    CHECK(!p.Sent());
  }

  // ---- texts ----
  {  // NUL, bidi and a 1 MiB text are passed whole, byte for byte
    Fake p;
    std::string hostile("a\0b\xE2\x80\xAE" "c", 7);
    RunPaste(p, hostile, 200, true);
    CHECK(p.written == hostile && p.written.size() == 7);
    Fake q;
    std::string big(1024 * 1024, 'z');
    RunPaste(q, big, 200, true);
    CHECK(q.written.size() == big.size());
  }
  {  // our own window is never a target
    Fake p;
    p.usable = false;
    CHECK(RunPaste(p, "x", 100, true) == PasteResult::kTargetGone);
    CHECK(!p.Sent());
  }

  // ---- order of the steps: write, activate, hide, read, then send ----
  // The window that was in front is activated while the picker is still the
  // foreground window, and only then is the picker hidden (W7). Kusunga's
  // watcher reads the pick before the keys go out (W7, third round).
  {
    Fake p;
    RunPaste(p, "x", 200, true);
    CHECK(p.log.size() == 5);
    CHECK(p.log.size() == 5 && p.log[0] == "write" && p.log[1] == "activate" &&
          p.log[2] == "hide" && p.log[3] == "read" &&
          p.log[4].rfind("send", 0) == 0);
  }

  // ---- key names: every damaged form is refused ----
  uint32_t vk = 0;
  const char* bad[] = {"",    " ",   "V",    "A",     "F1",   "f0",   "f13",
                       "f01", "f1 ", "f100", "f-1",   "f+1",  "fa",   "ff",
                       "vv",  "10",  "00",   "Space", "space ", "spac", "enter",
                       "tab", "esc", "é",    "\xC3\xA9", "\xEF\xBC\xA1" /*fullwidth A*/,
                       "\xD9\xA3" /*arabic 3*/, "-", "+", ",", "\t", "\n"};
  for (const char* b : bad) CHECK(!ParseKey(b, &vk));
  CHECK(!ParseKey(std::string("a\0", 2), &vk));
  CHECK(!ParseKey(std::string("\0", 1), &vk));
  CHECK(!ParseKey(std::string("f1\0", 3), &vk));
  CHECK(!ParseKey(std::string(100000, 'a'), &vk));
  // every good name has its own code
  std::vector<uint32_t> codes;
  std::vector<std::string> names;
  for (char c = 'a'; c <= 'z'; c++) names.push_back(std::string(1, c));
  for (char c = '0'; c <= '9'; c++) names.push_back(std::string(1, c));
  for (int i = 1; i <= 12; i++) names.push_back("f" + std::to_string(i));
  names.push_back("space");
  for (const auto& n : names) {
    CHECK(ParseKey(n, &vk));
    for (uint32_t c : codes) CHECK(c != vk);
    codes.push_back(vk);
  }
  CHECK(codes.size() == 49);

  // ---- modifier names ----
  uint32_t m = 0;
  CHECK(!ParseModifiers({"ctrl", "ctrl", "bogus"}, &m));
  CHECK(!ParseModifiers({"CTRL"}, &m));
  CHECK(!ParseModifiers({""}, &m));
  CHECK(!ParseModifiers({"win"}, &m));
  CHECK(!ParseModifiers({"cmd"}, &m));
  CHECK(ParseModifiers({"ctrl", "ctrl"}, &m) && m == kModControl);
  CHECK(ParseModifiers({"ctrl", "alt", "shift", "meta"}, &m) && m == 0xF);
  CHECK(IsUsableShortcut(0xF));
  CHECK(!IsUsableShortcut(kModShift));

  // ---- placement on odd screens ----
  {  // a second screen to the left, with negative coordinates
    Rect work{-1920, 0, 0, 1040};
    Rect f = PickerFrame(work, 1.0);
    CHECK(f.left >= work.left && f.right <= work.right);
    CHECK(f.top >= work.top && f.bottom <= work.bottom);
    Rect t = ToastFrame(-5, 1035, work, 1.0);
    CHECK(t.left >= work.left && t.right <= work.right);
    CHECK(t.top >= work.top && t.bottom <= work.bottom);
  }
  {  // 300% text-scaling laptop: 1280 x 720 points at scale 3
    Rect work{0, 0, 3840, 2160 - 120};
    Rect f = PickerFrame(work, 3.0);
    CHECK(f.Width() == 1680 && f.Height() == 1260);
    CHECK(f.bottom <= work.bottom && f.top >= work.top);
  }
  {  // a work area narrower than the minimum: never wider than the screen
    // (the spec's 240 point minimum height wins over a shorter screen)
    Rect work{0, 0, 320, 200};
    Rect f = PickerFrame(work, 1.0);
    CHECK(f.Width() <= work.Width());
    CHECK(f.top == work.top);
  }
  {  // a work area that is exactly the minimum
    Rect work{0, 0, 360, 240};
    Rect f = PickerFrame(work, 1.0);
    CHECK(f.Width() == 360 && f.Height() == 240);
    CHECK(f.left == 0 && f.top == 0);
  }
  {  // pointer outside every screen picks the first, never crashes
    std::vector<Rect> areas{{0, 0, 100, 100}};
    CHECK(PickAreaContaining(-50, -50, areas) == 0);
    CHECK(PickAreaContaining(100, 100, areas) == 0);  // edges are exclusive
    CHECK(PickAreaContaining(99, 99, areas) == 0);
  }

  // ---- shell windows ----
  CHECK(!IsShellWindowClass(""));
  CHECK(!IsShellWindowClass("shell_traywnd"));  // class names are case-exact
  CHECK(!IsShellWindowClass("Shell_TrayWnd "));
  CHECK(IsShellWindowClass("WorkerW"));

  if (failures == 0) std::printf("all picker edge checks passed\n");
  return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
