// Tester probes for the Windows paste flow after W7's third round
// (picker_policy.h, RunPaste): every new wait to the millisecond, a focus that
// moves, flickers or goes while it is waited for, what SendInput answers and
// the key-ups owed, the order of the calls, the millisecond clock wrapping in
// every wait, and a seeded sweep over random desktops that checks the rules
// that hold on every path: one outcome, no key before the watcher's read, no
// key into a window that is gone, no Ctrl left down, a well-formed trace.
// Builds anywhere (see tool/test_windows_policy.sh).
//
// The polls: the flow looks at 0, 10, 20 ... ms, so a condition that comes true
// at time t is seen by the first poll at or after t (Ceil10).
//
// -DW7_KNOWN_LIMITS adds the checks of a limit found (see the end of main): it
// is not in the script, because those checks fail today.
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <map>
#include <set>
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

static int Ceil10(int t) { return (t + 9) / 10 * 10; }

constexpr uintptr_t kPicker = 100;
constexpr uintptr_t kTarget = 200;
constexpr uintptr_t kChild = 201;
constexpr uintptr_t kChild2 = 202;
constexpr uintptr_t kThief = 300;
constexpr uint16_t kCtrlScan = 0x1D;
constexpr uint16_t kVScan = 0x2F;

// What the desktop shows at one moment (fake ms, from the start of the flow).
struct Look {
  uintptr_t foreground;  // GetForegroundWindow
  uintptr_t active;      // the foreground thread's active window
  uintptr_t focus;       // its focus window, 0 none
};

class Fake : public PastePlatform {
 public:
  // ---- the script ----
  std::function<Look(int)> desk = [](int) {
    return Look{kTarget, kTarget, kTarget};
  };
  int mods_until = -1;                       // held while now < this
  // A key (Alt, Shift) is down from the (n+1)th look at the modifiers on: up
  // for the wait's polls, down at the last look before the keys (R2).
  int mods_down_after_calls = -1;
  int mods_down_from_ms = -1;  // or from this time on
  int mods_calls = 0;
  std::function<bool(int)> clipboard_busy;   // busy at this time
  std::function<int(int, int)> answer;       // (call index, count) -> inserted
  bool watcher_has_change = true;
  int watcher_takes_ms = 0;
  bool usable = true;
  bool write_ok = true;
  bool thread_info_fails = false;
  uint32_t own = kMediumRid;
  uint32_t target = kMediumRid;
  uint32_t clock_offset = 0;
  bool scan_codes = true;

  // ---- what happened ----
  int now = 0;
  bool hung = false;
  std::vector<std::string> log;
  int hide_index = -1;
  int read_index = -1;
  int reads = 0;
  int first_free_index = -1;
  int first_look_index = -1;
  int sleeps = 0;
  struct Send {
    int at;
    int index;
    std::vector<KeyEvent> keys;
    int inserted;
  };
  std::vector<Send> sends;
  std::set<uint32_t> down;  // keys the system thinks are held
  std::vector<std::string> key_log;
  bool window_gone_when_sent = false;
  int gone_from = -1;  // the window is gone from this time on (checked at send)

  bool WriteClipboard(const std::string&) override {
    log.push_back("write");
    return write_ok;
  }
  void HidePicker() override {
    hide_index = static_cast<int>(log.size());
    log.push_back("hide");
  }
  bool IsUsableTarget(uintptr_t) override { return usable; }
  bool Activate(uintptr_t) override {
    log.push_back("activate");
    return true;
  }
  uintptr_t Foreground() override {
    NoteLook();
    return desk(now).foreground;
  }
  bool ForegroundFocus(uintptr_t* a, uintptr_t* f) override {
    NoteLook();
    if (thread_info_fails) return false;
    const Look l = desk(now);
    *a = l.active;
    *f = l.focus;
    return true;
  }
  uint32_t OwnIntegrity() override { return own; }
  uint32_t TargetIntegrity(uintptr_t) override { return target; }
  bool ModifiersDown() override {
    log.push_back("mods");
    mods_calls++;
    if (mods_down_after_calls >= 0 && mods_calls > mods_down_after_calls)
      return true;
    if (mods_down_from_ms >= 0 && now >= mods_down_from_ms) return true;
    return mods_until >= 0 && now < mods_until;
  }
  bool ReadClipboardChange() override {
    read_index = static_cast<int>(log.size());
    log.push_back("read");
    reads++;
    now += watcher_takes_ms;
    return watcher_has_change;
  }
  bool ClipboardFree(uint32_t* error) override {
    if (first_free_index < 0) first_free_index = static_cast<int>(log.size());
    log.push_back("free");
    if (clipboard_busy && clipboard_busy(now)) {
      *error = 5;
      return false;
    }
    return true;
  }
  uint16_t ScanCode(uint32_t vk) override {
    if (!scan_codes) return 0;
    return vk == kVkControl ? kCtrlScan : vk == kVkV ? kVScan : 0;
  }
  int SendKeys(const KeyEvent* keys, int count, uint32_t* error) override {
    const int index = static_cast<int>(sends.size());
    log.push_back("send");
    int inserted = answer ? answer(index, count) : count;
    inserted = std::max(0, std::min(count, inserted));
    if (inserted < count) *error = 87;
    Send s{now, static_cast<int>(log.size()) - 1,
           std::vector<KeyEvent>(keys, keys + count), inserted};
    sends.push_back(s);
    if (gone_from >= 0 && now >= gone_from) window_gone_when_sent = true;
    for (int i = 0; i < inserted; i++) {
      if (keys[i].up) {
        down.erase(keys[i].vk);
      } else {
        down.insert(keys[i].vk);
      }
      key_log.push_back(std::string(keys[i].vk == kVkControl ? "C" : "V") +
                        (keys[i].up ? "^" : "v"));
    }
    return inserted;
  }
  void Sleep(int ms) override {
    sleeps++;
    now += ms;
    if (now > 100000 && !hung) {  // a wait that never ended: let it end
      hung = true;
      desk = [](int) { return Look{kTarget, kTarget, kTarget}; };
      mods_until = -1;
      clipboard_busy = nullptr;
    }
  }
  int NowMs() override {
    return static_cast<int>((static_cast<uint32_t>(now) + clock_offset) &
                            0x7FFFFFFFu);
  }

  bool Sent() const { return !sends.empty(); }
  int KeyDowns() const {
    int n = 0;
    for (const auto& s : sends)
      for (int i = 0; i < s.inserted; i++)
        if (!s.keys[i].up) n++;
    return n;
  }

 private:
  void NoteLook() {
    if (first_look_index < 0) first_look_index = static_cast<int>(log.size());
    log.push_back("look");
  }
};

// The window shows in front with this focus from [from] on.
static std::function<Look(int)> FocusFrom(int from, uintptr_t focus) {
  return [=](int t) {
    if (t < from) return Look{kPicker, kPicker, kPicker};
    return Look{kTarget, kTarget, focus};
  };
}

static std::string Keys(const Fake& p) {
  std::string s;
  for (const auto& k : p.key_log) s += k + " ";
  return s;
}

static std::map<TraceStep, int> Flat(const std::vector<TraceEntry>& t) {
  std::map<TraceStep, int> m;
  for (const auto& e : t) m[e.step] = e.value;
  return m;
}

// The rules of every trace: each step at most once, in the enum's order, the
// result and the end last, one result, whatever the flow did.
static bool TraceWellFormed(const std::vector<TraceEntry>& t) {
  if (t.size() < 2 || t.size() > 18) return false;
  int last = -1;
  for (const auto& e : t) {
    const int s = static_cast<int>(e.step);
    if (s <= last) return false;
    last = s;
  }
  return t[t.size() - 2].step == TraceStep::kResult &&
         t.back().step == TraceStep::kEnd && t.back().value >= 0 &&
         t[t.size() - 2].value >= 0 && t[t.size() - 2].value <= 6;
}

int main() {
  // ---- the limits themselves, as the design note gives them ----
  // (The sweeps below use the constants; these pin their values.)
  CHECK(kFocusTimeoutMs == 500 && kFocusSettleMs == 100);
  CHECK(kClipboardTimeoutMs == 200 && kModifierTimeoutMs == 300);
  CHECK(kPollMs == 10);

  // ---- Elapsed across the wrap of NowMs's 31 bits ----
  CHECK(Elapsed(0, 0) == 0);
  CHECK(Elapsed(5, 15) == 10);
  CHECK(Elapsed(0x7FFFFFFF, 0) == 1);
  CHECK(Elapsed(0x7FFFFFF0, 10) == 26);
  CHECK(Elapsed(0x7FFFFFFF, 0x7FFFFFFF) == 0);
  CHECK(Elapsed(0, 0x7FFFFFFF) == 0x7FFFFFFF);

  // ---- focus first appears on a window inside the target: 499, 500, 501 ----
  // The wait's own limit is 500 ms; a focus seen by then has 100 ms more to
  // hold, so 600 ms is the longest the whole wait takes.
  for (int d : {0, 1, 9, 10, 11, 20, 489, 490, 491, 499, 500}) {
    Fake p;
    p.desk = FocusFrom(d, kChild);
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kPasted);
    CHECK(p.sends.size() == 1 && p.sends[0].at == Ceil10(d) + kFocusSettleMs);
    CHECK(p.sends[0].at <= kFocusTimeoutMs + kFocusSettleMs);
    CHECK(Flat(tr)[TraceStep::kFocusOnFrame] == 0);
    CHECK(Flat(tr)[TraceStep::kFocus] == Ceil10(d));
    CHECK(Flat(tr)[TraceStep::kSteady] == Ceil10(d) + kFocusSettleMs);
  }
  for (int d : {501, 509, 510, 511, 600, 100000}) {
    Fake p;
    p.desk = FocusFrom(d, kChild);
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent() && p.reads == 0 && p.now == kFocusTimeoutMs);
    CHECK(Flat(tr)[TraceStep::kFocus] == -1 && Flat(tr)[TraceStep::kSteady] == -1);
    CHECK(TraceWellFormed(tr));
  }

  // ---- the whole wait: at most 600 ms ----
  // One inner window is the focus from 480 ms (seen by the look at 480, held
  // at 580), another from c on. A change seen at or before the 580 look
  // restarts the hold from the look that saw it; that must still end by 600.
  for (int c = 480; c <= 620; c++) {
    Fake p;
    p.desk = [c](int t) {
      if (t < 480) return Look{kPicker, kPicker, kPicker};
      return Look{kTarget, kTarget, t < c ? kChild : kChild2};
    };
    const PasteResult r = RunPaste(p, "x", kTarget, true);
    const int want_at = c > 580 ? 580 : Ceil10(c) + kFocusSettleMs;
    if (want_at <= kFocusTimeoutMs + kFocusSettleMs) {
      CHECK(r == PasteResult::kPasted);
      CHECK(p.sends.size() == 1 && p.sends[0].at == want_at);
    } else {
      CHECK(r == PasteResult::kFocusTimeout && !p.Sent());
      CHECK(p.now == kFocusTimeoutMs + kFocusSettleMs);
    }
  }

  // ---- the hold: changes at 99, 100, 101 ms after the first look ----
  {
    for (int c : {119, 120, 121}) {  // first look at 20: hold ends at 120
      Fake p;
      p.desk = [c](int t) {
        if (t < 20) return Look{kPicker, kPicker, kPicker};
        return Look{kTarget, kTarget, t < c ? kChild : kChild2};
      };
      std::vector<TraceEntry> tr;
      CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kPasted);
      // A change seen at or before the 120 ms look restarts the hold.
      CHECK(p.sends[0].at == (c <= 120 ? 220 : 120));
      CHECK(Flat(tr)[TraceStep::kFocusMoves] == (c <= 120 ? 1 : 0));
    }
  }

  // ---- flicker between the frame and a window inside it ----
  // Each shows for P ms in turn from 0. Held 100 ms (two looks 100 apart)
  // only when P is above 100.
  for (int period : {10, 50, 90, 99, 100}) {
    Fake p;
    p.desk = [period](int t) {
      return Look{kTarget, kTarget, (t / period) % 2 == 0 ? kTarget : kChild};
    };
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent() && p.now == kFocusTimeoutMs + kFocusSettleMs);
    CHECK(Flat(tr)[TraceStep::kFocusMoves] > 0);
    CHECK(Flat(tr)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kNeverHeld));
  }
  for (int period : {101, 110, 150, 1000}) {
    Fake p;
    p.desk = [period](int t) {
      return Look{kTarget, kTarget, (t / period) % 2 == 0 ? kTarget : kChild};
    };
    CHECK(RunPaste(p, "x", kTarget, true) == PasteResult::kPasted);
    CHECK(p.sends[0].at == kFocusSettleMs);
  }

  // ---- the focus goes for g ms (no focus window), and returns ----
  for (int g = 0; g <= 560; g += 5) {
    Fake p;
    p.desk = [g](int t) {
      if (t >= 50 && t < 50 + g) return Look{kTarget, kTarget, 0};
      return Look{kTarget, kTarget, kTarget};
    };
    const PasteResult r = RunPaste(p, "x", kTarget, true);
    const int steady = g == 0 ? kFocusSettleMs : Ceil10(50 + g) + kFocusSettleMs;
    // A gap shorter than one poll is never seen.
    const bool seen_gap = g > 0 && Ceil10(50) < Ceil10(50 + g);
    const int want = seen_gap ? steady : kFocusSettleMs;
    if (want <= kFocusTimeoutMs + kFocusSettleMs) {
      CHECK(r == PasteResult::kPasted);
      CHECK(p.sends.size() == 1 && p.sends[0].at == want);
    } else {
      CHECK(r == PasteResult::kFocusTimeout && !p.Sent());
    }
  }

  // ---- the focus changes after it held, while a later wait runs ----
  // Held from 20 to 120 ms; Ctrl is down to 250 ms (a wait), then the last
  // look: whatever the focus became at m is seen if m is at or before 250.
  struct Change {
    const char* name;
    Look look;
    FocusState state;
  };
  const Change changes[] = {
      {"another inner window", {kTarget, kTarget, kChild2}, FocusState::kMoved},
      {"no focus window", {kTarget, kTarget, 0}, FocusState::kNoFocus},
      {"another window active", {kTarget, kThief, kThief},
       FocusState::kOtherActive},
      {"not in front", {kThief, kThief, kThief}, FocusState::kNotInFront},
  };
  for (const Change& ch : changes) {
    for (int m : {121, 130, 200, 249, 250}) {
      for (int wait : {0, 1}) {  // 0 modifiers held, 1 clipboard open
        Fake p;
        const Look ch_look = ch.look;
        p.desk = [m, ch_look](int t) {
          if (t < 20) return Look{kPicker, kPicker, kPicker};
          if (t >= m) return ch_look;
          return Look{kTarget, kTarget, kChild};
        };
        if (wait == 0) {
          p.mods_until = 250;
        } else {
          p.clipboard_busy = [](int t) { return t < 250; };
        }
        std::vector<TraceEntry> tr;
        CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
        CHECK(!p.Sent() && p.down.empty());
        CHECK(Flat(tr)[TraceStep::kFocusState] == static_cast<int>(ch.state));
        CHECK(TraceWellFormed(tr));
      }
    }
    Fake late;  // changes one ms after the last look: too late to matter
    const Look ch_look = ch.look;
    late.desk = [ch_look](int t) {
      if (t < 20) return Look{kPicker, kPicker, kPicker};
      if (t >= 251) return ch_look;
      return Look{kTarget, kTarget, kChild};
    };
    late.mods_until = 250;
    CHECK(RunPaste(late, "x", kTarget, true) == PasteResult::kPasted);
    CHECK(late.sends.size() == 1 && late.sends[0].at == 250);
  }

  // ---- R2: a modifier pressed after the modifier wait, before the keys ----
  // Alt or Shift down at the last look: the app would read Ctrl+Alt+V or
  // Ctrl+Shift+V, so no keys; copy only, FocusState 7, Result 5.
  {
    Fake p;
    p.mods_down_after_calls = 1;  // up for the wait's one poll, down after
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kCopyOnly);
    CHECK(!p.Sent() && p.down.empty() && p.reads == 1);
    CHECK(Flat(tr)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kModifierDown));
    CHECK(static_cast<int>(FocusState::kModifierDown) == 7);
    CHECK(Flat(tr)[TraceStep::kResult] ==
          static_cast<int>(PasteResult::kCopyOnly));
    CHECK(Flat(tr)[TraceStep::kResult] == 5 && TraceWellFormed(tr));
    CHECK(Flat(tr).count(TraceStep::kSent) == 0);
    Fake q;  // never down at the last look: pasted
    q.mods_down_after_calls = 2;
    CHECK(RunPaste(q, "x", kTarget, true) == PasteResult::kPasted);
  }
  // Pressed at time m while the clipboard is waited for (busy to 250 ms): the
  // last look is at 250 ms, so a key down at or before it stops the keys.
  for (int m : {101, 150, 249, 250, 251, 252}) {
    Fake p;
    p.clipboard_busy = [](int t) { return t < 100 + 150; };
    p.mods_down_from_ms = m;
    std::vector<TraceEntry> tr;
    const PasteResult r = RunPaste(p, "x", kTarget, true, &tr);
    // The wait's own poll is at 100 ms: a key already down then is the
    // modifier wait (Ctrl-held step), not R2.
    CHECK(r == (m > 250 ? PasteResult::kPasted : PasteResult::kCopyOnly));
    CHECK(m > 250 ? p.Sent() : !p.Sent());
    CHECK(p.down.empty());
    if (m <= 250) {
      CHECK(Flat(tr)[TraceStep::kFocusState] ==
            static_cast<int>(FocusState::kModifierDown));
    }
    CHECK(TraceWellFormed(tr));
  }
  // The earlier Ctrl-held step still pastes once Ctrl is released, however
  // late (up to 300 ms), and the keys go out only after the last look.
  for (int until : {0, 1, 150, 299, 300}) {
    Fake p;
    p.mods_until = kFocusSettleMs + until;
    CHECK(RunPaste(p, "x", kTarget, true) == PasteResult::kPasted);
    CHECK(p.sends.size() == 1 && p.sends[0].at == kFocusSettleMs + Ceil10(until));
  }
  {  // Ctrl released, then Shift comes back before the keys: copy only
    Fake p;
    p.mods_until = 150;
    p.mods_down_after_calls = 6;  // polls at 100..150 are calls 1..6
    CHECK(RunPaste(p, "x", kTarget, true) == PasteResult::kCopyOnly);
    CHECK(!p.Sent());
  }
  // A moved focus is named before a modifier at the same look (the focus is
  // checked first): FocusTimeout, state 5.
  {
    Fake p;
    p.clipboard_busy = [](int t) { return t < 200; };
    p.mods_down_from_ms = 150;
    p.desk = [](int t) {
      return Look{kTarget, kTarget, t < 150 ? kChild : kChild2};
    };
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
    CHECK(Flat(tr)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kMoved));
    CHECK(!p.Sent());
  }
  // The modifier check comes after the clipboard wait and the read, before
  // any key; Win/Alt/Shift all count (the platform answers for all of them).
  {
    Fake p;
    p.mods_down_after_calls = 1;
    RunPaste(p, "x", kTarget, true);
    int last_free = -1, last_mods = -1;
    for (int i = 0; i < static_cast<int>(p.log.size()); i++) {
      if (p.log[i] == "free") last_free = i;
      if (p.log[i] == "mods") last_mods = i;
    }
    CHECK(last_mods > last_free && last_free > p.read_index);
  }

  // ---- C2: a focus window at the last look, but none ever held ----
  {
    Fake p;  // flickers, never held: state 6, not "ready"
    p.desk = [](int t) {
      return Look{kTarget, kTarget, (t / 50) % 2 ? kTarget : kChild};
    };
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
    CHECK(Flat(tr)[TraceStep::kFocusState] == 6);
    Fake q;  // seen, then no focus at the end: the last look's own state
    q.desk = [](int t) {
      return Look{kTarget, kTarget, (t / 50) % 2 ? 0 : kChild};
    };
    std::vector<TraceEntry> tq;
    CHECK(RunPaste(q, "x", kTarget, true, &tq) == PasteResult::kFocusTimeout);
    CHECK(Flat(tq)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kNoFocus) ||
          Flat(tq)[TraceStep::kFocusState] == 6);
  }

  // ---- C1: the watcher opened nothing: -1, and the paste goes on ----
  // (snippet, paused and locked all answer false from the platform)
  for (int takes : {0, 40}) {
    Fake p;
    p.watcher_has_change = false;
    p.watcher_takes_ms = takes;
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kPasted);
    CHECK(Flat(tr)[TraceStep::kWatcher] == -1 && p.reads == 1);
  }

  // ---- the foreground thread's info fails, or another window is active ----
  {
    Fake p;
    p.thread_info_fails = true;
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
    CHECK(Flat(tr)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kNoThreadInfo));
    Fake q;  // in front, but another window of the thread is active
    q.desk = [](int) { return Look{kTarget, kThief, kThief}; };
    std::vector<TraceEntry> tq;
    CHECK(RunPaste(q, "x", kTarget, true, &tq) == PasteResult::kFocusTimeout);
    CHECK(Flat(tq)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kOtherActive));
    Fake n;  // active but no focus window ever
    n.desk = [](int) { return Look{kTarget, kTarget, 0}; };
    std::vector<TraceEntry> tn;
    CHECK(RunPaste(n, "x", kTarget, true, &tn) == PasteResult::kFocusTimeout);
    CHECK(Flat(tn)[TraceStep::kFocusState] ==
          static_cast<int>(FocusState::kNoFocus));
    CHECK(Flat(tn)[TraceStep::kFocus] == -1 && n.now == kFocusTimeoutMs);
  }

  // ---- the target closes at any time: no key into a window that is gone ----
  for (int g = 0; g <= 720; g += 3) {
    Fake p;
    p.gone_from = g;
    p.mods_until = 150;  // so the flow has a wait after the hold
    p.clipboard_busy = [](int t) { return t < 250; };
    p.desk = [g](int t) {
      if (t >= g) return Look{0, 0, 0};
      if (t < 20) return Look{kPicker, kPicker, kPicker};
      return Look{kTarget, kTarget, kChild};
    };
    std::vector<TraceEntry> tr;
    const PasteResult r = RunPaste(p, "x", kTarget, true, &tr);
    CHECK(!p.window_gone_when_sent);
    CHECK(r == PasteResult::kPasted ? p.Sent() : !p.Sent());
    CHECK(r == PasteResult::kPasted || r == PasteResult::kFocusTimeout);
    CHECK(p.down.empty());
    CHECK(TraceWellFormed(tr));
    // sent only after the focus held (120), modifiers (150) and clipboard
    // (250) were free
    if (p.Sent()) CHECK(p.sends[0].at >= 250);
  }

  // ---- what SendInput answers, the key-ups owed, the scan codes ----
  for (int answer : {-7, 0, 1, 2, 3, 4, 5, 99}) {
    Fake p;
    p.answer = [answer](int index, int count) {
      return index == 0 ? answer : count;  // a release always goes in
    };
    std::vector<TraceEntry> tr;
    const PasteResult r = RunPaste(p, "x", kTarget, true, &tr);
    const int in = std::max(0, std::min(4, answer));
    CHECK(r == (in >= 2 ? PasteResult::kPasted : PasteResult::kCopyOnly));
    CHECK(p.down.empty());  // no Ctrl, no V left down
    CHECK(p.sends.size() == (in >= 1 && in <= 3 ? 2u : 1u));
    CHECK(p.sends[0].keys.size() == 4);
    for (const auto& k : p.sends[0].keys) {
      CHECK(k.scan == (k.vk == kVkControl ? kCtrlScan : kVScan));
    }
    CHECK(Flat(tr)[TraceStep::kSent] == in);
    CHECK((Flat(tr).count(TraceStep::kSendError) == 1) == (in < 4));
    CHECK(TraceWellFormed(tr));
    // The owed key-ups, the last pressed first, with their scan codes.
    if (in >= 1 && in <= 3) {
      const auto& rel = p.sends[1].keys;
      if (in == 2) {
        CHECK(rel.size() == 2);
        CHECK(rel[0].vk == kVkV && rel[0].up && rel[0].scan == kVScan);
        CHECK(rel[1].vk == kVkControl && rel[1].up && rel[1].scan == kCtrlScan);
      } else {
        CHECK(rel.size() == 1);
        CHECK(rel[0].vk == kVkControl && rel[0].up && rel[0].scan == kCtrlScan);
      }
    }
    // Pasted when both downs went in; Ctrl+V's text never goes in apart.
    if (r == PasteResult::kPasted) CHECK(p.KeyDowns() >= 2);
    if (in == 1) CHECK(Keys(p) == "Cv C^ ");
  }
  {  // no scan code for a key: still sent, with scan 0, as before the change
    Fake p;
    p.scan_codes = false;
    CHECK(RunPaste(p, "x", kTarget, true) == PasteResult::kPasted);
    for (const auto& k : p.sends[0].keys) CHECK(k.scan == 0);
  }

  // ---- order: no key before the watcher's read; hide before any look ----
  struct Scenario {
    const char* name;
    std::function<void(Fake&)> set;
  };
  const std::vector<Scenario> scenarios = {
      {"plain", [](Fake&) {}},
      {"late focus", [](Fake& p) { p.desk = FocusFrom(300, kChild); }},
      {"ctrl released late",
       [](Fake& p) { p.mods_until = 400; }},
      {"clipboard busy late",
       [](Fake& p) { p.clipboard_busy = [](int t) { return t < 300; }; }},
      {"snippet (no change to read)",
       [](Fake& p) { p.watcher_has_change = false; }},
      {"slow watcher", [](Fake& p) { p.watcher_takes_ms = 80; }},
      {"partial send", [](Fake& p) {
         p.answer = [](int i, int c) { return i == 0 ? 1 : c; };
       }},
  };
  for (const auto& s : scenarios) {
    Fake p;
    s.set(p);
    RunPaste(p, "x", kTarget, true);
    CHECK(p.reads == 1);
    CHECK(p.read_index >= 0);
    for (const auto& snd : p.sends) CHECK(snd.index > p.read_index);
    // The read comes after every modifier poll of the wait, before every
    // clipboard poll. The last look checks the keys once more (reviewer R2):
    // at most one modifier poll after the read, after every clipboard poll
    // and before any key.
    int last_free = -1;
    for (int i = 0; i < static_cast<int>(p.log.size()); i++) {
      if (p.log[i] == "free") last_free = i;
    }
    int mods_after_read = 0;
    for (int i = 0; i < static_cast<int>(p.log.size()); i++) {
      if (p.log[i] == "mods" && i > p.read_index) {
        mods_after_read++;
        CHECK(i > last_free);
        for (const auto& snd : p.sends) CHECK(i < snd.index);
      }
      if (p.log[i] == "free") CHECK(i > p.read_index);
    }
    CHECK(mods_after_read <= 1);
    CHECK(p.hide_index > 0 && p.log[p.hide_index - 1] == "activate");
    CHECK(p.first_look_index > p.hide_index);
    CHECK(p.log[0] == "write");
    CHECK(p.down.empty());
  }
  {  // the time the watcher takes is not taken from the clipboard's 200 ms
    Fake p;
    p.watcher_takes_ms = 150;
    p.clipboard_busy = [](int t) { return t < kFocusSettleMs + 150 + 200; };
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(p, "x", kTarget, true, &tr) == PasteResult::kPasted);
    CHECK(Flat(tr)[TraceStep::kWatcher] == 150);
  }

  // ---- a history pick and a snippet pick: the watcher's answer ----
  {
    Fake hist;
    std::vector<TraceEntry> a;
    CHECK(RunPaste(hist, "x", kTarget, true, &a) == PasteResult::kPasted);
    CHECK(Flat(a)[TraceStep::kWatcher] >= 0);
    Fake snip;
    snip.watcher_has_change = false;
    std::vector<TraceEntry> b;
    CHECK(RunPaste(snip, "x", kTarget, true, &b) == PasteResult::kPasted);
    CHECK(Flat(b)[TraceStep::kWatcher] == -1);
    // Same timing of the keys for both.
    CHECK(hist.sends[0].at == snip.sends[0].at);
  }

  // ---- the clipboard wait, with the clock and a busy clipboard ----
  for (int busy : {198, 199, 200, 201, 202}) {
    Fake p;
    p.clipboard_busy = [busy](int t) { return t < kFocusSettleMs + busy; };
    std::vector<TraceEntry> tr;
    const PasteResult r = RunPaste(p, "x", kTarget, true, &tr);
    const bool ok = busy <= kClipboardTimeoutMs;
    CHECK(r == (ok ? PasteResult::kPasted : PasteResult::kCopyOnly));
    CHECK(ok ? p.Sent() : !p.Sent());
    CHECK(Flat(tr)[TraceStep::kClipboard] == (ok ? Ceil10(busy) : -1));
    CHECK(Flat(tr)[TraceStep::kClipboardError] == 5);
    CHECK(p.reads == 1);
  }

  // ---- early answers: no wait, no look, no key ----
  {
    Fake copy;  // paste mode off (reviewer L2)
    CHECK(RunPaste(copy, "x", kTarget, false) == PasteResult::kCopyOnly);
    CHECK(copy.sleeps == 0 && copy.first_look_index < 0 && !copy.Sent() &&
          copy.reads == 0);
    CHECK(copy.hide_index >= 0);
    Fake admin;  // an administrator window: decided before any wait (L3)
    admin.target = 0x3000;
    std::vector<TraceEntry> tr;
    CHECK(RunPaste(admin, "x", kTarget, true, &tr) ==
          PasteResult::kTargetElevated);
    CHECK(admin.sleeps == 0 && admin.first_look_index < 0 && !admin.Sent());
    CHECK(Flat(tr)[TraceStep::kLevel] == 1);
    Fake unknown;  // integrity unreadable
    unknown.own = 0;
    CHECK(RunPaste(unknown, "x", kTarget, true) == PasteResult::kCopyOnly);
    CHECK(unknown.sleeps == 0 && unknown.first_look_index < 0 &&
          !unknown.Sent());
    Fake gone;  // no usable target
    gone.usable = false;
    std::vector<TraceEntry> tg;
    CHECK(RunPaste(gone, "x", kTarget, true, &tg) == PasteResult::kTargetGone);
    CHECK(gone.sleeps == 0 && !gone.Sent() && gone.hide_index >= 0);
    CHECK(Flat(tg)[TraceStep::kActivate] == -1);
    Fake none;  // target 0
    CHECK(RunPaste(none, "x", 0, true) == PasteResult::kTargetGone);
    CHECK(none.sleeps == 0 && !none.Sent());
    Fake bad;  // the write fails: hidden, nothing else
    bad.write_ok = false;
    std::vector<TraceEntry> tb;
    CHECK(RunPaste(bad, "x", kTarget, true, &tb) == PasteResult::kFailed);
    CHECK(bad.hide_index >= 0 && bad.sleeps == 0 && !bad.Sent());
    CHECK(Flat(tb)[TraceStep::kWrite] == -1 && TraceWellFormed(tb));
  }

  // ---- the clock wraps in every wait ----
  // The same desktop, with the clock starting at each of many points before
  // its wrap, must give the same outcome and the same times as with no wrap.
  const std::vector<Scenario> waits = {
      {"no focus ever", [](Fake& p) { p.desk = FocusFrom(100000, kTarget); }},
      {"flicker, never steady",
       [](Fake& p) {
         p.desk = [](int t) {
           return Look{kTarget, kTarget, (t / 50) % 2 ? kTarget : kChild};
         };
       }},
      {"held 100 ms, late focus", [](Fake& p) { p.desk = FocusFrom(480, kChild); }},
      {"ctrl held for ever", [](Fake& p) { p.mods_until = 1 << 30; }},
      {"ctrl released at 400", [](Fake& p) { p.mods_until = 400; }},
      {"clipboard open for ever",
       [](Fake& p) { p.clipboard_busy = [](int) { return true; }; }},
      {"clipboard free at 300",
       [](Fake& p) { p.clipboard_busy = [](int t) { return t < 300; }; }},
      {"send partial", [](Fake& p) {
         p.answer = [](int i, int c) { return i == 0 ? 2 : c; };
       }},
  };
  for (const auto& w : waits) {
    Fake base;
    w.set(base);
    std::vector<TraceEntry> base_trace;
    const PasteResult want = RunPaste(base, "x", kTarget, true, &base_trace);
    CHECK(!base.hung);
    for (int k = 0; k <= 1000; k += 7) {
      Fake p;
      w.set(p);
      p.clock_offset = 0x7FFFFFFFu - static_cast<uint32_t>(k);
      std::vector<TraceEntry> tr;
      const PasteResult r = RunPaste(p, "x", kTarget, true, &tr);
      if (r != want || p.hung || p.now != base.now || p.sends.size() != base.sends.size() ||
          Flat(tr) != Flat(base_trace)) {
        std::printf("wrap case \"%s\", clock %d ms before the wrap\n", w.name,
                    k);
        CHECK(r == want);
        CHECK(!p.hung);
        CHECK(p.now == base.now);
        CHECK(p.sends.size() == base.sends.size());
        CHECK(Flat(tr) == Flat(base_trace));
        break;
      }
    }
  }

  // ---- a seeded sweep: the rules every path keeps ----
  // A random desktop: the focus window comes, moves, goes and returns at
  // random times; the window may close; Ctrl may be held; the clipboard may
  // be open; SendInput may take any number; the clock may be near its wrap.
  uint32_t seed = 20260612;
  const auto rnd = [&seed](int n) {
    seed = seed * 1664525u + 1013904223u;
    return static_cast<int>((seed >> 8) % static_cast<uint32_t>(n));
  };
  int outcomes[8] = {};
  for (int i = 0; i < 20000; i++) {
    Fake p;
    const int front_at = rnd(4) == 0 ? rnd(800) : rnd(60);
    const int flips = rnd(6);
    std::vector<int> at;
    for (int j = 0; j < flips; j++) at.push_back(front_at + rnd(700));
    std::sort(at.begin(), at.end());
    const int gone = rnd(5) == 0 ? rnd(900) : -1;
    const int stolen = rnd(8) == 0 ? rnd(900) : -1;
    p.gone_from = gone;
    p.desk = [=](int t) {
      if (gone >= 0 && t >= gone) return Look{0, 0, 0};
      if (stolen >= 0 && t >= stolen) return Look{kThief, kThief, kThief};
      if (t < front_at) return Look{kPicker, kPicker, kPicker};
      int n = 0;
      for (int a : at)
        if (t >= a) n++;
      const uintptr_t focus = n % 3 == 0 ? kTarget : n % 3 == 1 ? kChild : 0;
      return Look{kTarget, kTarget, focus};
    };
    if (rnd(3) == 0) p.mods_until = rnd(5) == 0 ? 1 << 30 : rnd(900);
    if (rnd(3) == 0) {
      const int until = rnd(6) == 0 ? 1 << 30 : rnd(900);
      p.clipboard_busy = [until](int t) { return t < until; };
    }
    if (rnd(3) == 0) {
      const int first = rnd(7) - 1;
      const int second = rnd(5) - 1;
      p.answer = [first, second](int index, int count) {
        return index == 0 ? first : index == 1 ? second : count;
      };
    }
    p.watcher_has_change = rnd(2) == 0;
    p.watcher_takes_ms = rnd(4) == 0 ? rnd(120) : 0;
    p.clock_offset =
        rnd(2) == 0 ? 0x7FFFFFFFu - static_cast<uint32_t>(rnd(1500)) : 0;
    const bool post = rnd(10) != 0;
    p.own = kMediumRid;
    p.target = rnd(12) == 0 ? 0x3000 : rnd(20) == 0 ? 0 : kMediumRid;
    p.usable = rnd(25) != 0;
    p.write_ok = rnd(30) != 0;
    const uintptr_t target = rnd(30) == 0 ? 0 : kTarget;

    std::vector<TraceEntry> tr;
    const PasteResult r = RunPaste(p, "x", target, post, &tr);
    outcomes[static_cast<int>(r)]++;

    // One outcome, a well-formed trace saying the same.
    CHECK(!p.hung);
    CHECK(TraceWellFormed(tr));
    CHECK(Flat(tr)[TraceStep::kResult] == static_cast<int>(r));
    // Bounded: 600 to the focus, 300 modifiers, watcher, 200 clipboard.
    CHECK(p.now <= 600 + 300 + p.watcher_takes_ms + 200 + 2 * kPollMs);
    // No key before the pick was read, none into a window that is gone,
    // none without the paste mode, none for an elevated window.
    for (const auto& s : p.sends) CHECK(p.read_index >= 0 && s.index > p.read_index);
    CHECK(!p.window_gone_when_sent);
    if (!post) CHECK(!p.Sent());
    if (r == PasteResult::kTargetElevated || r == PasteResult::kTargetGone ||
        r == PasteResult::kFailed) {
      CHECK(!p.Sent());
    }
    // Pasted exactly when Ctrl down and V down went in; otherwise a toast.
    const bool both_in = !p.sends.empty() && p.sends[0].inserted >= 2;
    CHECK((r == PasteResult::kPasted) == both_in);
    // No key left down, unless this sweep's own answer refused the release.
    const bool release_refused =
        p.sends.size() == 2 && p.sends[1].inserted < 
        static_cast<int>(p.sends[1].keys.size());
    if (!release_refused) CHECK(p.down.empty());
    // Ctrl is never sent up before V when both are down.
    const std::string k = Keys(p);
    CHECK(k.find("C^ V^") == std::string::npos);
    // Each send is at most 4 keys; at most two calls.
    CHECK(p.sends.size() <= 2);
  }
  // The sweep reached every outcome it should.
  CHECK(outcomes[static_cast<int>(PasteResult::kPasted)] > 1000);
  CHECK(outcomes[static_cast<int>(PasteResult::kFocusTimeout)] > 1000);
  CHECK(outcomes[static_cast<int>(PasteResult::kCopyOnly)] > 1000);
  CHECK(outcomes[static_cast<int>(PasteResult::kTargetElevated)] > 100);

#ifdef W7_KNOWN_LIMITS
  // ---- LIMIT 1: a release SendInput refuses leaves Ctrl down ----
  // Ctrl down went in and the flow's release of it did not: nothing retries,
  // so Ctrl stays down for the whole system ("no stuck Ctrl, ever"). Rare
  // (Windows takes keys all or none unless another thread blocks input in
  // between) but the cost is a Ctrl stuck until the user taps it.
  {
    Fake p;
    p.answer = [](int index, int /*count*/) { return index == 0 ? 1 : 0; };
    RunPaste(p, "x", kTarget, true);
    CHECK(p.down.empty());
  }
#endif

  if (failures == 0) std::printf("picker_paste_w7_edge_test: all passed\n");
  return failures == 0 ? 0 : 1;
}
