// Tester probes for the W7 paste hand-off and the E1 Esc hand-off
// (picker_policy.h: RunPaste, RunClose, PlanClose). Builds anywhere (see
// tool/test_windows_policy.sh).
//
// picker_policy_test.cpp has a pretend desktop (FakeDesktop) the developer
// built together with the fix. This file has its own, written separately from
// the Microsoft Learn rules for ShowWindow (SW_HIDE "hides the window and
// activates another window"), SetForegroundWindow (the foreground process may
// set the foreground window; another one may be refused and its taskbar button
// flashes; the window is active a moment later) and GUITHREADINFO (hwndActive,
// hwndFocus). It is a different shape on purpose: it has knobs for the
// developer's two unverified premises, so the flow is tested when they are
// false, and the checks are properties ("never sends keys that are lost,
// never sends into another window, always ends in a toast or a paste") swept
// over many desktops, not one expected log.
//
//   Premise (a): SetForegroundWindow from the foreground thread deactivates
//     our window before it returns. Knob deact_ms: our window stays active
//     this long after an accepted Activate.
//   Premise (b): hiding a window that is not active activates nothing. Knob
//     hide_always_activates.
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

class Desk : public PastePlatform {
 public:
  static constexpr uintptr_t kPicker = 100;
  static constexpr uintptr_t kNotepad = 200;
  static constexpr uintptr_t kOther = 300;

  // ---- the desktop, as each test sets it ----
  uintptr_t hide_pick = kOther;  // what Windows activates on SW_HIDE (0: none)
  bool foreign_refused = true;   // SetForegroundWindow from a background process
  bool refuse_all = false;
  int act_ms = 15;               // accepted call -> window is active
  int focus_ms = 0;              // Notepad active -> hwndFocus set (-1 never)
  int deact_ms = 0;              // premise (a)
  bool hide_always_activates = false;  // premise (b)
  int focus_lost_at = -1;        // Notepad's focus goes (absolute ms)
  int gone_at = -1;              // Notepad is destroyed (absolute ms)
  int mods_until = -1;           // Ctrl still down until (absolute ms)
  bool write_ok = true;
  // GetGUIThreadInfo reads the thread's own queue: it can still say "active
  // window, focus window" for Notepad while another process has the
  // foreground (the queue is updated by Notepad's thread, not by ours).
  bool stale_notepad_focus = false;

  // ---- what happened ----
  std::vector<std::string> log;
  int now = 0;
  int hidden_at = -1;
  int flashes = 0;
  uintptr_t activated_by_hide = 0;
  uintptr_t pasted_into = 0;
  int sends = 0;
  bool keys_lost = false;
  bool history_on_screen = false;

  bool WriteClipboard(const std::string&) override {
    log.push_back("write");
    return write_ok;
  }
  void HidePicker() override {
    log.push_back("hide");
    Settle();
    Hide();
  }
  // Esc's LeavePicker.
  void PutAway(RestoreShow show) {
    log.push_back("put");
    Settle();
    if (TakesPickerOffScreen(show)) {
      Hide();
    } else {
      history_on_screen = true;  // the picker window is the history window
    }
  }
  bool IsUsableTarget(uintptr_t w) override {
    Settle();
    return (w == kNotepad && !Gone()) || w == kOther;
  }
  bool Activate(uintptr_t w) override {
    log.push_back("activate");
    Settle();
    if (w == kNotepad && Gone()) return false;  // SetForegroundWindow fails
    if (queue_ == w) return true;
    const bool allowed = !refuse_all && (queue_ == kPicker || queue_ == 0 ||
                                         !foreign_refused);
    if (!allowed) {
      flashes++;
      return false;
    }
    queue_ = w;
    fg_ = 0;
    pend_ = w;
    pend_at_ = now + act_ms;
    if (picker_active_ && deact_at_ < 0) deact_at_ = now + deact_ms;
    return true;
  }
  uintptr_t Foreground() override {
    Settle();
    return fg_;
  }
  // GetGUIThreadInfo for the foreground thread: the window in front and, once
  // its focus is back, the same window as the focus window.
  bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override {
    Settle();
    if (stale_notepad_focus && !Gone()) {
      *active = kNotepad;
      *focus = kNotepad;
      return true;
    }
    *active = fg_;
    *focus = fg_ != 0 && Focus(fg_) ? fg_ : 0;
    return true;
  }
  // Tests only: [w] is the active window and there is a focus window.
  bool HasKeyboardFocus(uintptr_t w) {
    uintptr_t active = 0;
    uintptr_t focus = 0;
    return ForegroundFocus(&active, &focus) && active == w && focus != 0;
  }
  uint32_t OwnIntegrity() override { return kMediumRid; }
  uint32_t TargetIntegrity(uintptr_t) override { return kMediumRid; }
  bool ModifiersDown() override { return mods_until >= 0 && now < mods_until; }
  bool ReadClipboardChange() override { return false; }
  bool ClipboardFree(uint32_t*) override { return true; }
  uint16_t ScanCode(uint32_t) override { return 0; }
  int SendKeys(const KeyEvent*, int count, uint32_t*) override {
    Settle();
    sends++;
    log.push_back("send");
    if (fg_ != 0 && Focus(fg_)) {
      pasted_into = fg_;
    } else {
      keys_lost = true;
    }
    return count;
  }
  void Sleep(int ms) override { now += ms; }
  int NowMs() override { return now; }

  bool Did(const char* what) const {
    for (const auto& l : log)
      if (l == what) return true;
    return false;
  }

 private:
  uintptr_t queue_ = kPicker;
  uintptr_t fg_ = kPicker;
  uintptr_t pend_ = 0;
  int pend_at_ = 0;
  int focus_at_ = 0;
  bool picker_active_ = true;
  int deact_at_ = -1;

  bool Gone() const { return gone_at >= 0 && now >= gone_at; }
  void Settle() {
    if (Gone() && (fg_ == kNotepad || pend_ == kNotepad)) {
      if (pend_ == kNotepad) pend_ = 0;
      if (fg_ == kNotepad) fg_ = 0;
      if (queue_ == kNotepad) queue_ = 0;
    }
    if (pend_ != 0 && now >= pend_at_) {
      fg_ = pend_;
      focus_at_ = pend_ == kNotepad ? (focus_ms < 0 ? -1 : pend_at_ + focus_ms)
                                    : pend_at_;
      pend_ = 0;
    }
    if (deact_at_ >= 0 && now >= deact_at_) {
      picker_active_ = false;
      deact_at_ = -1;
    }
  }
  bool Focus(uintptr_t w) const {
    if (w == kNotepad && Gone()) return false;
    if (fg_ != w || focus_at_ < 0 || now < focus_at_) return false;
    if (w == kNotepad && focus_lost_at >= 0 && now >= focus_lost_at) {
      return false;
    }
    return true;
  }
  void Hide() {
    if (hidden_at >= 0) return;
    hidden_at = now;
    if (!picker_active_ && !hide_always_activates) return;  // nothing to hand on
    picker_active_ = false;
    deact_at_ = -1;
    activated_by_hide = hide_pick;
    queue_ = hide_pick;
    fg_ = 0;
    pend_ = hide_pick;
    pend_at_ = now + act_ms;
  }
};
using D = Desk;

static void Close(D& d, RestoreShow show, uintptr_t target) {
  RunClose(
      show, target, [&d](uintptr_t w) { d.Activate(w); },
      [&d, show] { d.PutAway(show); });
}

// The earliest poll time (a multiple of 10 from 0) at or after [t].
static int PollAtOrAfter(int t, int from) {
  int p = from;
  while (p < t) p += 10;
  return p;
}

int main() {
  // ---- 1. A clean desktop (a and b hold): the outcome is exactly what the
  // timing says, to the millisecond ----
  // Notepad is active at act_ms, has its focus at act_ms + focus_ms. The wait
  // polls at 0, 10 ... 500 ms to see it, then every 10 ms until the same
  // focus has held for kFocusSettleMs (W7, third round).
  {
    int cases = 0;
    for (int act : {0, 1, 15, 250, 499, 500, 501}) {
      for (int focus : {0, 1, 8, 250, 499, 500, 501, -1}) {
        for (int mods : {-1, 5, 299, 300, 301, 600}) {
          for (int lost : {-1, 0, 100, 400}) {
            D d;
            d.act_ms = act;
            d.focus_ms = focus;
            d.mods_until = mods;
            d.focus_lost_at = lost;
            const PasteResult r = RunPaste(d, "x", D::kNotepad, true);
            cases++;
            // The oracle, from the spec text.
            const bool focus_in_time = focus >= 0 && act + focus <= 500;
            PasteResult want = PasteResult::kFocusTimeout;
            if (focus_in_time) {
              const int ready_at = PollAtOrAfter(act + focus, 0);
              // The first poll at which the focus is there; it has held
              // still at steady_at. Focus lost by then: it never holds, and
              // it does not come back.
              const int steady_at = ready_at + kFocusSettleMs;
              const bool lost_first = lost >= 0 && lost <= steady_at;
              if (!lost_first) {
                // The modifier wait polls every 10 ms from steady_at, up to
                // 300 ms after it.
                const int mods_end = PollAtOrAfter(mods, steady_at);
                if (mods > steady_at + 300) {
                  want = PasteResult::kCopyOnly;
                } else {
                  const int send_at = mods < 0 ? steady_at : mods_end;
                  want = (lost >= 0 && lost <= send_at)
                             ? PasteResult::kFocusTimeout
                             : PasteResult::kPasted;
                }
              }
            }
            if (r != want) {
              std::printf("case act=%d focus=%d mods=%d lost=%d got=%s want=%s\n",
                          act, focus, mods, lost, PasteResultName(r),
                          PasteResultName(want));
            }
            CHECK(r == want);
            CHECK(!d.keys_lost);
            CHECK((r == PasteResult::kPasted) == (d.sends == 1));
            CHECK(d.pasted_into == 0 || d.pasted_into == D::kNotepad);
            CHECK(d.flashes == 0 && d.activated_by_hide == 0);
            CHECK(d.hidden_at == 0);
          }
        }
      }
    }
    CHECK(cases == 7 * 8 * 6 * 4);
  }

  // ---- 2. Both premises, true and false, with every Windows choice: the
  // flow never loses keys silently and never pastes into another window ----
  {
    int cases = 0, pasted = 0, timed_out = 0;
    for (uintptr_t pick : {D::kOther, D::kNotepad, uintptr_t(0)}) {
      for (bool refused : {true, false}) {
        for (bool refuse_all : {false, true}) {
          for (int deact : {0, 1, 5, 40}) {          // premise (a)
            for (bool always : {false, true}) {      // premise (b)
              for (int act : {0, 15, 120}) {
                for (int focus : {0, 8, 300, -1}) {
                  for (bool post : {true, false}) {
                    D d;
                    d.hide_pick = pick;
                    d.foreign_refused = refused;
                    d.refuse_all = refuse_all;
                    d.deact_ms = deact;
                    d.hide_always_activates = always;
                    d.act_ms = act;
                    d.focus_ms = focus;
                    const PasteResult r = RunPaste(d, "x", D::kNotepad, post);
                    cases++;
                    // Never a lost keystroke, never into another window.
                    CHECK(!d.keys_lost);
                    CHECK(d.pasted_into == 0 || d.pasted_into == D::kNotepad);
                    // "pasted" (no toast) only when keys really arrived.
                    CHECK((r == PasteResult::kPasted) == (d.pasted_into != 0));
                    CHECK(r == PasteResult::kPasted ? post : true);
                    if (!post) CHECK(d.sends == 0);
                    // Every other answer has Dart show the "Copied" toast;
                    // none of them is "failed", the text was written.
                    CHECK(r == PasteResult::kPasted ||
                          r == PasteResult::kFocusTimeout ||
                          r == PasteResult::kCopyOnly);
                    // The picker is always gone, at once, and the wait is
                    // bounded: 500 ms to see the focus, 100 more for it to
                    // hold still (no modifiers are held here).
                    CHECK(d.hidden_at == 0);
                    CHECK(d.now <= kFocusTimeoutMs + kFocusSettleMs);
                    if (r == PasteResult::kPasted) pasted++;
                    if (r == PasteResult::kFocusTimeout) timed_out++;
                  }
                }
              }
            }
          }
        }
      }
    }
    CHECK(cases == 3 * 2 * 2 * 4 * 2 * 3 * 4 * 2);
    // The sweep reaches both outcomes (a sweep that only pasted, or only
    // timed out, would prove nothing).
    CHECK(pasted > 100 && timed_out > 100);
  }

  // ---- 2b. The window is "in front" only by GetForegroundWindow: a thread
  // report of focus alone (stale, or from a background thread) never sends ----
  {
    for (uintptr_t pick : {D::kOther, uintptr_t(0)}) {
      for (bool refuse_all : {false, true}) {
        D d;
        d.stale_notepad_focus = true;
        d.refuse_all = refuse_all;
        d.hide_always_activates = true;
        d.hide_pick = pick;
        CHECK(RunPaste(d, "x", D::kNotepad, true) ==
              PasteResult::kFocusTimeout);
        CHECK(!d.Did("send") && !d.keys_lost && d.pasted_into == 0);
      }
    }
  }

  // ---- 3. Premise (a) false, spelt out: the picker is still the active
  // window when it hides ----
  {
    // Windows then picks the next window itself and the activation asked for
    // is overtaken. With another window picked: the paste times out into the
    // toast, with a "send" never made.
    D d;
    d.deact_ms = 40;
    d.hide_pick = D::kOther;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(d.activated_by_hide == D::kOther);
    CHECK(!d.Did("send") && d.pasted_into == 0 && !d.keys_lost);
    CHECK(d.now >= 500 && d.now <= 510);
    // Windows picks Notepad (it was next in the Z order): it pastes.
    D e;
    e.deact_ms = 40;
    e.hide_pick = D::kNotepad;
    CHECK(RunPaste(e, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(e.pasted_into == D::kNotepad);
    // With a deactivation that is immediate (premise (a) holds), the same
    // desktop pastes whatever Windows would pick.
    D f;
    f.deact_ms = 0;
    f.hide_pick = D::kOther;
    CHECK(RunPaste(f, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(f.activated_by_hide == 0);
  }

  // ---- 4. Premise (b) false, spelt out: hiding an inactive window still
  // activates another one ----
  {
    D d;
    d.hide_always_activates = true;
    d.hide_pick = D::kOther;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!d.Did("send") && !d.keys_lost);
    D e;
    e.hide_always_activates = true;
    e.hide_pick = D::kNotepad;
    CHECK(RunPaste(e, "x", D::kNotepad, true) == PasteResult::kPasted);
  }

  // ---- 5. The target changes under the flow ----
  {
    // Destroyed before it is active (15 ms): no key, no wrong window, no
    // crash. With a slow activation the wait is still running when it goes.
    for (int gone : {0, 1, 14, 15}) {
      D d;
      d.gone_at = gone;
      const PasteResult r = RunPaste(d, "x", D::kNotepad, true);
      CHECK(!d.keys_lost && d.pasted_into == 0);
      CHECK(r == PasteResult::kFocusTimeout || r == PasteResult::kTargetGone);
      CHECK(!d.Did("send"));
      CHECK(d.hidden_at == 0);
    }
    for (int gone : {1, 100, 300, 499}) {
      D slow;
      slow.act_ms = 500;
      slow.gone_at = gone;
      CHECK(RunPaste(slow, "x", D::kNotepad, true) ==
            PasteResult::kFocusTimeout);
      CHECK(!slow.Did("send") && !slow.keys_lost);
    }
    // Destroyed while its focus is holding still (seen at 20 ms): it never
    // holds, nothing is sent.
    D settling;
    settling.gone_at = 21;
    CHECK(RunPaste(settling, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    CHECK(!settling.Did("send") && !settling.keys_lost);
    // Destroyed after the keys went out (at 120 ms): the flow already said
    // "pasted".
    D late;
    late.gone_at = 121;
    CHECK(RunPaste(late, "x", D::kNotepad, true) == PasteResult::kPasted);
    // Focus lost between the confirmation and the keys (Ctrl still held):
    // checked again, nothing sent.
    D lost;
    lost.mods_until = 200;
    lost.focus_lost_at = 150;
    CHECK(RunPaste(lost, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!lost.Did("send") && !lost.keys_lost);
    // Lost one poll after the keys went out: pasted.
    D after;
    after.mods_until = 200;
    after.focus_lost_at = 201;
    CHECK(RunPaste(after, "x", D::kNotepad, true) == PasteResult::kPasted);
  }

  // ---- 6. Ctrl or Shift still held when the keys would go ----
  {
    // Held for the whole 300 ms: no keys, text kept, picker gone.
    D d;
    d.mods_until = 100000;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kCopyOnly);
    CHECK(!d.Did("send") && d.hidden_at == 0 && d.now <= 500 + 300 + 20);
    // Released 299 ms after the focus held still (seen at 20 ms, still at
    // 120 ms): pasted, not as Ctrl+Shift+V.
    D e;
    e.mods_until = 20 + kFocusSettleMs + 299;
    CHECK(RunPaste(e, "x", D::kNotepad, true) == PasteResult::kPasted);
    // The modifier wait starts after the focus wait, not with the flow: a
    // slow focus does not eat the modifier time.
    D f;
    f.act_ms = 450;
    f.mods_until = 450 + kFocusSettleMs + 300;
    CHECK(RunPaste(f, "x", D::kNotepad, true) == PasteResult::kPasted);
  }

  // ---- 7. No target, our own window, an unusable one ----
  {
    D none;
    CHECK(RunPaste(none, "x", 0, true) == PasteResult::kTargetGone);
    CHECK(!none.Did("activate") && !none.Did("send") && none.hidden_at == 0);
    D ours;
    CHECK(RunPaste(ours, "x", D::kPicker, true) == PasteResult::kTargetGone);
    CHECK(!ours.Did("activate") && !ours.Did("send"));
    D dead;
    dead.gone_at = 0;
    CHECK(RunPaste(dead, "x", D::kNotepad, true) == PasteResult::kTargetGone);
    CHECK(!dead.Did("activate") && !dead.Did("send") && dead.hidden_at == 0);
    // The write fails: failed, nothing activated, the picker still goes.
    D bad;
    bad.write_ok = false;
    CHECK(RunPaste(bad, "x", D::kNotepad, true) == PasteResult::kFailed);
    CHECK(!bad.Did("activate") && !bad.Did("send") && bad.hidden_at == 0);
  }

  // ---- 8. Esc: every way the history window can come back, with and without
  // a window to go back to ----
  {
    const RestoreShow all[] = {
        RestoreShow::kHide, RestoreShow::kMinimizedNoActivate,
        RestoreShow::kShowNoActivate, RestoreShow::kShowActivate,
        RestoreShow::kShowMaximizedActivate};
    for (RestoreShow show : all) {
      const bool off = show == RestoreShow::kHide ||
                       show == RestoreShow::kMinimizedNoActivate;
      // No window to go back to: put away only, nothing activated.
      D none;
      Close(none, show, 0);
      CHECK(none.log == (std::vector<std::string>{"put"}));
      // A window to go back to: exactly one activation, before the put away
      // when the picker leaves the screen, after it when the history window
      // comes back.
      D d;
      Close(d, show, D::kNotepad);
      if (off) {
        CHECK(d.log == (std::vector<std::string>{"activate", "put"}));
      } else {
        CHECK(d.log == (std::vector<std::string>{"put", "activate"}));
      }
      d.Sleep(500);
      CHECK(d.Foreground() == D::kNotepad && d.HasKeyboardFocus(D::kNotepad));
      CHECK(d.flashes == 0 && d.activated_by_hide == 0);
    }
  }

  // ---- 9. Esc, the whole decision chain: ClosePlan -> DecideRestoreShow ->
  // RunClose, for every saved state of the history window ----
  {
    int cases = 0;
    for (bool manage_visible : {false, true}) {
      for (bool has_target : {false, true}) {
        for (bool saved_visible : {false, true}) {
          for (bool saved_min : {false, true}) {
            for (bool saved_max : {false, true}) {
              const ClosePlan plan = PlanClose(manage_visible, has_target);
              const RestoreShow show =
                  DecideRestoreShow(saved_visible, saved_min, plan.show_manage,
                                    plan.activate_kusunga, saved_max);
              // From the spec, not from the code: the history window ends on
              // screen only if it was on screen, not minimised, and was
              // visible when the picker opened.
              const bool history_back =
                  saved_visible && !saved_min && manage_visible;
              CHECK(TakesPickerOffScreen(show) == !history_back);
              // Kusunga is activated by Esc only when it was in front and
              // there is no other window: never with a target.
              CHECK(!(has_target && plan.activate_kusunga));
              CHECK(plan.reactivate_target == has_target);
              D d;
              Close(d, show, has_target ? D::kNotepad : 0);
              if (!has_target) {
                CHECK(d.log == (std::vector<std::string>{"put"}));
              } else if (history_back) {
                CHECK(d.log == (std::vector<std::string>{"put", "activate"}));
                CHECK(d.history_on_screen);
              } else {
                CHECK(d.log == (std::vector<std::string>{"activate", "put"}));
                CHECK(d.hidden_at == 0 && !d.history_on_screen);
              }
              cases++;
            }
          }
        }
      }
    }
    CHECK(cases == 32);
  }

  // ---- 10. Esc on desktops where the premises fail or Windows refuses: the
  // picker still goes, nothing is sent, and a window Windows refuses is not
  // forced ----
  {
    for (RestoreShow show :
         {RestoreShow::kHide, RestoreShow::kMinimizedNoActivate,
          RestoreShow::kShowNoActivate}) {
      for (bool refuse_all : {false, true}) {
        for (int deact : {0, 40}) {
          for (bool always : {false, true}) {
            for (uintptr_t pick : {D::kOther, D::kNotepad, uintptr_t(0)}) {
              D d;
              d.refuse_all = refuse_all;
              d.deact_ms = deact;
              d.hide_always_activates = always;
              d.hide_pick = pick;
              Close(d, show, D::kNotepad);
              d.Sleep(600);
              CHECK(!d.Did("send"));
              const bool off = TakesPickerOffScreen(show);
              CHECK(off ? d.hidden_at == 0 : d.history_on_screen);
              // The fix's own case (a and b hold, not refused) always lands
              // the focus in Notepad.
              if (!refuse_all && deact == 0 && !always) {
                CHECK(d.Foreground() == D::kNotepad);
                CHECK(d.flashes == 0);
              }
            }
          }
        }
      }
    }
  }

  // ---- 11. Esc then an immediate pick: the second flow starts clean ----
  {
    D esc;
    Close(esc, RestoreShow::kHide, D::kNotepad);
    esc.Sleep(100);
    CHECK(esc.Foreground() == D::kNotepad);
    // The picker opens again from Notepad and a pick follows at once.
    D pick;
    pick.now = esc.now;
    CHECK(RunPaste(pick, "x", D::kNotepad, true) == PasteResult::kPasted);
  }

  if (failures == 0) std::printf("all picker handoff model checks passed\n");
  return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
