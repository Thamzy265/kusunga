// Tester probes for W5 (picker_policy.h RunRestore / RestoredStyle): the
// history window must never be left on screen when it should end hidden, on
// every way into the restore. A pretend window follows the Win32 rules that
// matter (SetWindowLongPtr GWL_STYLE only flips WS_VISIBLE; only ShowWindow or
// SetWindowPos shows or hides; SW_HIDE on a window whose WS_VISIBLE is clear
// does nothing). A small model of PickerBridge (EnterPicker, ShowToast,
// LeavePicker, ClosePicker, WindowDeactivated, HideToast) drives it with the
// policy functions, in the same order as picker_bridge.cpp (a Dart test,
// test/ci/picker_restore_bridge_guard_test.dart, reads the bridge to keep the
// model honest). Builds anywhere (see tool/test_windows_policy.sh).
#include <cstdint>
#include <cstdio>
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

constexpr uintptr_t kVisible = 0x10000000;   // WS_VISIBLE
constexpr uintptr_t kMinimize = 0x20000000;  // WS_MINIMIZE
constexpr uintptr_t kMaximize = 0x01000000;  // WS_MAXIMIZE
constexpr uintptr_t kPopup = 0x80000000;     // WS_POPUP
constexpr uintptr_t kOverlapped = 0x00CF0000;
constexpr uintptr_t kHigh = uintptr_t(1) << 40;  // a bit above 32

// The window. [on_screen] is what the user sees; the style bit is what Windows
// believes.
class Win : public RestorePlatform {
 public:
  uintptr_t style;
  bool on_screen;
  bool history_frame_seen = false;  // moved to the history frame while on screen
  // A style write left the bit disagreeing with the screen, even for a moment
  // (WS_VISIBLE given to a hidden window, or taken from one on screen).
  bool ever_disagreed = false;
  std::vector<std::string> log;

  explicit Win(uintptr_t s) : style(s), on_screen((s & kVisible) != 0) {}

  uintptr_t Style() override { return style; }
  void SetStyles(uintptr_t s) override {
    log.push_back("style");
    style = s;  // flips the bit only
    if (!Agrees()) ever_disagreed = true;
  }
  void MoveToSaved() override {
    log.push_back("move");
    if (on_screen) history_frame_seen = true;
  }
  void Show(RestoreShow s) override {
    if (s == RestoreShow::kHide) {
      log.push_back("hide");
      if ((style & kVisible) == 0) return;  // SW_HIDE on a "hidden" window
      style &= ~kVisible;
      on_screen = false;
    } else {
      log.push_back("show");
      style |= kVisible;
      on_screen = true;
    }
  }
  // SetWindowPos(SWP_SHOWWINDOW) as ApplySmallShape does.
  void SmallShape(uintptr_t base_style) {
    style = (base_style & ~(kMinimize | kMaximize)) | kPopup;
    style = (style & ~uintptr_t(0x00CF0000)) | kVisible;
    on_screen = true;
    log.clear();
  }
  bool Agrees() const { return on_screen == ((style & kVisible) != 0); }
};

// The bridge, as picker_bridge.cpp does it. The history window is one of
// hidden / normal / minimised / maximised.
enum class Hist { kHidden, kNormal, kMinimised, kMaximised };

struct Bridge {
  Win w;
  enum class Mode { kNormal, kPicker, kToast } mode = Mode::kNormal;
  bool saved = false;
  uintptr_t saved_style = 0;
  bool saved_visible = false, saved_min = false, saved_max = false;
  bool manage_was_visible = false;
  Hist h;
  int restores = 0;

  static uintptr_t HistStyle(Hist h) {
    uintptr_t s = kOverlapped | kHigh;
    if (h != Hist::kHidden) s |= kVisible;
    if (h == Hist::kMinimised) s |= kMinimize;
    if (h == Hist::kMaximised) s |= kMaximize;
    return s;
  }
  explicit Bridge(Hist hist) : w(HistStyle(hist)), h(hist) {}

  void Save() {
    if (saved) return;
    saved_style = w.style;
    saved_visible = (w.style & kVisible) != 0;
    saved_min = h == Hist::kMinimised;
    saved_max = h == Hist::kMaximised;
    saved = true;
  }
  void Enter() {
    if (mode == Mode::kNormal) {
      manage_was_visible = saved_visible_now() && !(h == Hist::kMinimised);
    } else if (mode == Mode::kToast) {
      manage_was_visible = false;
    }
    Save();
    mode = Mode::kPicker;
    Small();
  }
  bool saved_visible_now() const { return (w.style & kVisible) != 0; }
  void Small() { w.SmallShape(saved_style); h = Hist::kNormal; }
  void Toast() {
    if (mode == Mode::kPicker) return;
    Save();
    mode = Mode::kToast;
    Small();
  }
  void Restore(bool show_manage, bool activate) {
    if (!saved) return;
    saved = false;
    restores++;
    const RestoreShow show = DecideRestoreShow(saved_visible, saved_min,
                                               show_manage, activate, saved_max);
    RunRestore(w, saved_style, show);
    // What the window is now, for the next picker or toast.
    h = show == RestoreShow::kHide                  ? Hist::kHidden
        : show == RestoreShow::kMinimizedNoActivate ? Hist::kMinimised
        : show == RestoreShow::kShowMaximizedActivate ? Hist::kMaximised
                                                    : Hist::kNormal;
  }
  void Leave(bool show_manage, bool activate) {
    if (mode != Mode::kPicker) return;
    mode = Mode::kNormal;
    Restore(show_manage, activate);
  }
  void HideForPaste() { Leave(false, false); }
  void Close(bool has_target) {
    if (mode != Mode::kPicker) return;
    ClosePlan plan = PlanClose(manage_was_visible, has_target);
    Leave(plan.show_manage, plan.activate_kusunga);
  }
  void Deactivated() {
    if (mode != Mode::kPicker) return;
    Leave(manage_was_visible, false);
  }
  void HideToast() {
    if (mode != Mode::kToast) return;
    mode = Mode::kNormal;
    Restore(false, false);
  }
};

// What the user should see after the picker or the toast is gone and the
// history window started as [h].
static bool HistoryShouldShow(Hist h) { return h != Hist::kHidden; }

static int g_hist = 0;
static void CheckEndedAt(int line, const Bridge& b, bool expect_on_screen) {
  if (b.w.on_screen != expect_on_screen) std::printf("ended wrong: line %d hist %d\n", line, g_hist);
  CHECK(b.w.Agrees());
  CHECK(!b.w.ever_disagreed);
  CHECK(b.w.on_screen == expect_on_screen);
  CHECK((b.w.style & (kMinimize | kMaximize)) == 0 ||
        (b.w.style & kPopup) == 0);          // never the small shape any more
  CHECK((b.w.style & kPopup) == 0);          // the history frame style is back
  CHECK((b.w.style & kHigh) != 0);           // bits above 32 survive
  CHECK((b.w.style & kOverlapped) == kOverlapped);
}

#define CHECKEND(b, e) CheckEndedAt(__LINE__, b, e)

// The Windows calls RunRestore makes for [show], in order. A window that does
// not come back on screen (hidden, or minimised to its taskbar button) is
// hidden first and gets its style and rectangle while hidden (W5, R2). A
// minimised one is then shown minimised: by then the saved extended style
// (its taskbar button) and the saved rectangle (where un-minimising puts it)
// are back. A window that comes back on screen gets its style and rectangle,
// then its show command, as before W5.
static std::vector<std::string> ExpectedCalls(RestoreShow show) {
  if (show == RestoreShow::kHide) return {"hide", "style", "move"};
  if (show == RestoreShow::kMinimizedNoActivate) {
    return {"hide", "style", "move", "show"};
  }
  return {"style", "move", "show"};
}

int main() {
  const Hist kAll[] = {Hist::kHidden, Hist::kNormal, Hist::kMinimised,
                       Hist::kMaximised};

  // ---- the model can see W5: the old order (style, move, hide) fails it ----
  {
    Win w(kPopup | kVisible);
    w.SetStyles(kOverlapped);  // the saved style of a hidden history window
    w.MoveToSaved();
    w.Show(RestoreShow::kHide);
    CHECK(w.on_screen);   // still on screen ...
    CHECK(!w.Agrees());   // ... though Windows thinks it is hidden
    CHECK(w.ever_disagreed);
    CHECK(w.history_frame_seen);
  }
  // ---- ... and R2: the old order for a minimised window (style, move, then
  // minimise) shows the history frame and size on screen before it goes ----
  {
    Win w(kPopup | kVisible);
    w.SetStyles(kOverlapped | kVisible);
    w.MoveToSaved();
    w.Show(RestoreShow::kMinimizedNoActivate);
    CHECK(w.history_frame_seen);
  }

  // ---- every way out, from every start state ----
  for (Hist h : kAll) {
    g_hist = static_cast<int>(h);
    const bool shows = HistoryShouldShow(h);

    // Pick + paste (the PM's step): the picker hides for the paste.
    {
      Bridge b(h);
      b.Enter();
      b.HideForPaste();
      CHECK(b.restores == 1);
      // A history window that was on screen is hidden for the paste (it must
      // not cover the target) unless it was minimised, which stays minimised.
      // Neither is ever seen in the history frame and size on the way: the
      // minimised one is hidden before it gets them, too (R2).
      CHECKEND(b, h == Hist::kMinimised);
      CHECK(!b.w.history_frame_seen);
    }
    // Esc with a target to go back to, and without one.
    for (bool has_target : {true, false}) {
      Bridge b(h);
      b.Enter();
      b.Close(has_target);
      CHECK(b.restores == 1);
      if (h == Hist::kHidden) {
        CHECKEND(b, false);
        CHECK(!b.w.history_frame_seen);
      } else if (h == Hist::kMinimised) {
        // Stays minimised, and is never seen at its own size (R2).
        CHECKEND(b, true);
        CHECK(!b.w.history_frame_seen);
      } else {
        CHECKEND(b, true);  // comes back on screen, where it was
      }
    }
    // Click outside.
    {
      Bridge b(h);
      b.Enter();
      b.Deactivated();
      CHECK(b.restores == 1);
      CHECKEND(b, shows);
      // Only a history window that comes back on screen is seen in its frame
      // (R2: not a minimised one).
      if (h == Hist::kHidden || h == Hist::kMinimised) {
        CHECK(!b.w.history_frame_seen);
      }
    }
    // Copy-only pick: the picker leaves, then a toast, then HideToast. (Dart
    // hides the picker with a copy-only paste, then shows the toast.)
    {
      Bridge b(h);
      b.Enter();
      b.HideForPaste();
      b.Toast();
      CHECK(b.w.on_screen);
      b.HideToast();
      CHECK(b.restores == 2);
      // The history window is hidden after the first restore (not minimised)
      // so the toast starts from hidden; the toast must go for real.
      CHECKEND(b, h == Hist::kMinimised);
      CHECK(!b.w.history_frame_seen);  // by neither restore (R2)
    }
    // The toast alone over the history window (a copy outside the picker).
    {
      Bridge b(h);
      b.Toast();
      b.HideToast();
      CHECK(b.restores == 1);
      if (h == Hist::kHidden) {
        CHECKEND(b, false);
        CHECK(!b.w.history_frame_seen);
      } else if (h == Hist::kMinimised) {
        CHECKEND(b, true);
        CHECK(!b.w.history_frame_seen);  // R2
      } else {
        // Known and out of scope (finding 5 in the brief): a visible history
        // window is not brought back after a toast. It must at least agree.
        CHECK(b.w.Agrees());
        CHECK((b.w.style & kPopup) == 0);
      }
    }
    // The picker opens over a showing toast, then the user picks.
    {
      Bridge b(h);
      b.Toast();
      b.Enter();
      CHECK(b.mode == Bridge::Mode::kPicker);
      CHECK(!b.manage_was_visible);
      b.HideForPaste();
      CHECK(b.restores == 1);
      CHECKEND(b, h == Hist::kMinimised);
      CHECK(!b.w.history_frame_seen);  // R2
    }
    // The picker opens over a showing toast, then Esc / click outside.
    {
      Bridge b(h);
      b.Toast();
      b.Enter();
      b.Close(true);
      CHECKEND(b, h == Hist::kMinimised);
      CHECK(!b.w.history_frame_seen);  // R2
      Bridge c(h);
      c.Toast();
      c.Enter();
      c.Deactivated();
      CHECKEND(c, h == Hist::kMinimised);
      CHECK(!c.w.history_frame_seen);  // R2
    }
    // Two picks in a row: the second starts from where the first ended.
    {
      Bridge b(h);
      b.Enter();
      b.HideForPaste();
      const uintptr_t after_first = b.w.style;
      const bool shown_after_first = b.w.on_screen;
      b.Enter();
      b.HideForPaste();
      CHECK(b.restores == 2);
      CHECK(b.w.Agrees());
      CHECK(b.w.on_screen == shown_after_first);
      CHECK((b.w.style & kPopup) == 0);
      CHECK(!b.w.history_frame_seen);  // by neither pick (R2)
      (void)after_first;
    }
    // Calls with nothing saved or the wrong mode do nothing at all.
    {
      Bridge b(h);
      const uintptr_t before = b.w.style;
      b.HideForPaste();
      b.Close(true);
      b.Deactivated();
      b.HideToast();
      b.Restore(true, true);
      CHECK(b.restores == 0 && b.w.style == before && b.w.log.empty());
    }
    // Restore called twice: the second finds nothing saved.
    {
      Bridge b(h);
      b.Enter();
      b.Leave(false, false);
      b.Leave(false, false);
      b.HideToast();
      CHECK(b.restores == 1);
    }
  }

  // ---- RunRestore over every decision and every pair of styles ----
  {
    const uintptr_t saved_styles[] = {
        kOverlapped,
        kOverlapped | kVisible,
        kOverlapped | kVisible | kMinimize,
        kOverlapped | kVisible | kMaximize,
        kOverlapped | kMinimize | kMaximize | kHigh,
        0,
    };
    // The window as it is now: a small shape on screen. (Or already hidden,
    // as when a paste hid it and a toast has not come yet.)
    const uintptr_t nows[] = {kPopup | kVisible, kPopup, kVisible, 0};
    int cases = 0;
    for (int bits = 0; bits < 32; bits++) {
      const bool was_visible = bits & 1, was_min = bits & 2, show_manage = bits & 4,
                 activate = bits & 8, was_max = bits & 16;
      const RestoreShow show =
          DecideRestoreShow(was_visible, was_min, show_manage, activate, was_max);
      // A history window that was hidden is never shown by a restore, whatever
      // is asked; a minimised one only ever comes back minimised; a window
      // that is not to show is hidden; nothing shows without having been on
      // screen. (Independent of the Win32 calls.)
      if (!was_visible) CHECK(show == RestoreShow::kHide);
      if (was_visible && was_min) CHECK(show == RestoreShow::kMinimizedNoActivate);
      if (!show_manage && !(was_visible && was_min)) CHECK(show == RestoreShow::kHide);
      for (uintptr_t saved : saved_styles) {
        for (uintptr_t now : nows) {
          Win w(now);
          RunRestore(w, saved, show);
          cases++;
          // On screen exactly when the decision shows it.
          CHECK(w.on_screen == (show != RestoreShow::kHide));
          CHECK(w.Agrees());
          // Not even for a moment does the bit disagree with the screen: a
          // window hidden first gets a style without WS_VISIBLE.
          CHECK(!w.ever_disagreed);
          // The calls, in order (ExpectedCalls). A window that does not come
          // back on screen, hidden or minimised, is never seen in the history
          // frame and size on the way (W5, R2).
          CHECK(w.log == ExpectedCalls(show));
          if (show == RestoreShow::kHide ||
              show == RestoreShow::kMinimizedNoActivate) {
            CHECK(!w.history_frame_seen);
          }
          CHECK((w.style & (kMinimize | kMaximize)) == 0);
          // Every other saved bit is back, and bits above 32 too.
          const uintptr_t keep = ~(kVisible | kMinimize | kMaximize);
          CHECK((w.style & keep) == (saved & keep));
          // Running it again changes nothing that Windows or the screen know.
          const bool was_on = w.on_screen;
          RunRestore(w, saved, show);
          CHECK(w.Agrees() && w.on_screen == was_on);
        }
      }
    }
    CHECK(cases == 32 * 6 * 4);
  }

  // ---- RestoredStyle: the window's own WS_VISIBLE, nothing else from it ----
  for (uintptr_t saved : {kOverlapped, kOverlapped | kVisible,
                          kOverlapped | kVisible | kMinimize | kMaximize}) {
    for (uintptr_t cur : {uintptr_t(0), kVisible, kPopup, kPopup | kVisible,
                          kMinimize | kMaximize | kVisible}) {
      const uintptr_t r = RestoredStyle(saved, cur);
      CHECK((r & kVisible) == (cur & kVisible));
      CHECK((r & (kMinimize | kMaximize)) == 0);
      CHECK((r & ~kVisible) == (saved & ~(kVisible | kMinimize | kMaximize)));
    }
  }
  CHECK(kWindowVisibleStyle == 0x10000000);

  if (failures == 0) std::printf("picker_restore_edge_test: all passed\n");
  return failures == 0 ? 0 : 1;
}
