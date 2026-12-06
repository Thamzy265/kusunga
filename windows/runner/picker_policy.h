#ifndef RUNNER_PICKER_POLICY_H_
#define RUNNER_PICKER_POLICY_H_

// The rules of the Windows picker (design note `docs/design/history-picker.md`,
// "How paste works"), with no Windows dependencies so that they can be tested
// anywhere (picker_policy_test.cpp). The Windows calls live in
// picker_bridge.cpp, which only supplies a PastePlatform and a
// RestorePlatform.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <vector>

namespace kusunga {

// ---- Shortcut keys: the names Dart sends (lib/picker/shortcut.dart) ----

// The MOD_* values of RegisterHotKey.
constexpr uint32_t kModAlt = 0x1;
constexpr uint32_t kModControl = 0x2;
constexpr uint32_t kModShift = 0x4;
constexpr uint32_t kModWin = 0x8;

// Virtual-key code for a key name: a-z, 0-9, f1-f12 and space. False for
// anything else.
inline bool ParseKey(const std::string& name, uint32_t* vk) {
  if (name.size() == 1) {
    const char c = name[0];
    if (c >= 'a' && c <= 'z') {
      *vk = static_cast<uint32_t>(c - 'a' + 'A');
      return true;
    }
    if (c >= '0' && c <= '9') {
      *vk = static_cast<uint32_t>(c);
      return true;
    }
    return false;
  }
  if (name == "space") {
    *vk = 0x20;
    return true;
  }
  if (name.size() >= 2 && name.size() <= 3 && name[0] == 'f') {
    int n = 0;
    for (size_t i = 1; i < name.size(); i++) {
      if (name[i] < '0' || name[i] > '9') return false;
      n = n * 10 + (name[i] - '0');
    }
    if (name[1] == '0' || n < 1 || n > 12) return false;
    *vk = static_cast<uint32_t>(0x70 + n - 1);  // VK_F1 is 0x70
    return true;
  }
  return false;
}

// ctrl, alt, shift and meta (the Windows key). False for an unknown name.
inline bool ParseModifiers(const std::vector<std::string>& names,
                           uint32_t* mods) {
  uint32_t m = 0;
  for (const auto& n : names) {
    if (n == "ctrl") {
      m |= kModControl;
    } else if (n == "alt") {
      m |= kModAlt;
    } else if (n == "shift") {
      m |= kModShift;
    } else if (n == "meta") {
      m |= kModWin;
    } else {
      return false;
    }
  }
  *mods = m;
  return true;
}

// Shift alone would fire while typing: one of Ctrl, Alt or Win is needed.
inline bool IsUsableShortcut(uint32_t mods) {
  return (mods & (kModControl | kModAlt | kModWin)) != 0;
}

enum class HotKeyResult { kOk, kTaken, kInvalid };

// The answer Dart expects.
inline const char* HotKeyAnswer(HotKeyResult r) {
  switch (r) {
    case HotKeyResult::kOk:
      return "ok";
    case HotKeyResult::kTaken:
      return "taken";
    case HotKeyResult::kInvalid:
      break;
  }
  return "invalid";
}

// ---- Integrity levels (UIPI blocks SendInput into a higher level) ----

constexpr uint32_t kLowRid = 0x1000;
constexpr uint32_t kMediumRid = 0x2000;
constexpr uint32_t kHighRid = 0x3000;
constexpr uint32_t kSystemRid = 0x4000;

enum class SendDecision { kSend, kElevated, kUnknown };

// 0 means "could not be read". An unreadable level fails closed: nothing is
// sent.
inline SendDecision DecideSend(uint32_t own_level, uint32_t target_level) {
  if (own_level == 0 || target_level == 0) return SendDecision::kUnknown;
  return target_level > own_level ? SendDecision::kElevated
                                  : SendDecision::kSend;
}

// ---- Windows that are never a paste target ----

// The taskbar, the notification area, a menu and the desktop. When the picker
// is opened from the tray, the "window that had focus" can be one of these;
// Ctrl+V into them would be wrong, so the paste only copies.
inline bool IsShellWindowClass(const std::string& name) {
  static const char* const kClasses[] = {
      "Shell_TrayWnd",  "Shell_SecondaryTrayWnd", "NotifyIconOverflowWindow",
      "TrayNotifyWnd",  "#32768",                 "Progman",
      "WorkerW"};
  for (const char* c : kClasses) {
    if (name == c) return true;
  }
  return false;
}

// ---- Placement (UI spec, "Layout" and "Breakpoints") ----

struct Rect {
  int left, top, right, bottom;
  int Width() const { return right - left; }
  int Height() const { return bottom - top; }
};

constexpr double kPickerWidth = 560;
constexpr double kPickerHeight = 420;
constexpr double kMinWidth = 360;
constexpr double kMinHeight = 240;
constexpr double kToastWidth = 360;
constexpr double kToastHeight = 96;
constexpr double kToastGap = 12;

// [scale] is the DPI scale (1.0 at 96 dpi); [work] is in pixels.
// 560 x 420 points, centred across the work area and in its upper part. On a
// screen narrower than 800 points the width is 90% of it (at least 360).
inline Rect PickerFrame(Rect work, double scale) {
  const double screen_w = work.Width() / scale;
  const double screen_h = work.Height() / scale;
  double w = kPickerWidth;
  if (screen_w < 800) w = std::max(kMinWidth, screen_w * 0.9);
  w = std::min(w, screen_w);
  // Never taller than the screen, even when the screen is shorter than the
  // minimum height (the list scrolls).
  const double h = std::min(
      screen_h,
      std::max(kMinHeight, std::min({kPickerHeight, screen_h * 0.8, screen_h})));
  const int width = static_cast<int>(std::lround(w * scale));
  const int height = static_cast<int>(std::lround(h * scale));
  const int left = work.left + (work.Width() - width) / 2;
  int top = work.top + work.Height() / 6;
  if (top + height > work.bottom) top = std::max(work.top, work.bottom - height);
  return Rect{left, top, left + width, top + height};
}

// Just below and to the right of the pointer, kept inside [work].
inline Rect ToastFrame(int pointer_x, int pointer_y, Rect work, double scale) {
  const int width = static_cast<int>(std::lround(kToastWidth * scale));
  const int height = static_cast<int>(std::lround(kToastHeight * scale));
  const int gap = static_cast<int>(std::lround(kToastGap * scale));
  int left = pointer_x + gap;
  int top = pointer_y + gap;
  left = std::max(work.left, std::min(left, work.right - width));
  top = std::max(work.top, std::min(top, work.bottom - height));
  return Rect{left, top, left + width, top + height};
}

// The index of the area that contains the point; the first one if none does;
// -1 if there are no areas.
inline int PickAreaContaining(int x, int y, const std::vector<Rect>& areas) {
  for (size_t i = 0; i < areas.size(); i++) {
    const Rect& r = areas[i];
    if (x >= r.left && x < r.right && y >= r.top && y < r.bottom) {
      return static_cast<int>(i);
    }
  }
  return areas.empty() ? -1 : 0;
}

// ---- Esc: what the picker gives back (E1) ----

struct ClosePlan {
  bool show_manage;
  bool activate_kusunga;
  bool reactivate_target;
};

// The history window comes back without being activated, and the window the
// user was in gets the focus back. Kusunga is activated only if it was the
// window in front (there is no other target).
inline ClosePlan PlanClose(bool manage_was_visible, bool has_target) {
  return ClosePlan{manage_was_visible, manage_was_visible && !has_target,
                   has_target};
}

// ---- Putting the history window back after the picker or the toast (W1) ----

enum class RestoreShow {
  kHide,
  kMinimizedNoActivate,
  kShowNoActivate,
  kShowActivate,
  kShowMaximizedActivate
};

// A window that was hidden stays hidden and a minimised one stays minimised
// (it keeps its taskbar button); neither is ever activated by the restore.
// Only a history window that was on screen is shown again, and activated only
// if [activate].
// A maximised window is maximised again only on the activating path
// (SW_SHOWMAXIMIZED always activates); otherwise it returns at normal size.
inline RestoreShow DecideRestoreShow(bool was_visible, bool was_minimised,
                                     bool show_manage, bool activate,
                                     bool was_maximised = false) {
  if (was_visible && was_minimised) return RestoreShow::kMinimizedNoActivate;
  if (!was_visible || !show_manage) return RestoreShow::kHide;
  if (!activate) return RestoreShow::kShowNoActivate;
  return was_maximised ? RestoreShow::kShowMaximizedActivate
                       : RestoreShow::kShowActivate;
}

// The saved window style must not carry WS_MINIMIZE (0x20000000) or
// WS_MAXIMIZE (0x01000000): the window is positioned at its normal rectangle,
// and the minimised or maximised state is applied afterwards by the show
// command.
inline uintptr_t StyleForRestore(uintptr_t saved_style) {
  return saved_style & ~static_cast<uintptr_t>(0x20000000 | 0x01000000);
}

// The rectangle (in screen coordinates) to put the window back at. A normal
// window: its real rectangle. A minimised or maximised one: GetWindowPlacement's
// rcNormalPosition, which is relative to the primary monitor's work area, so
// the work-area origin is added.
inline Rect RectToRestore(bool is_normal, Rect window_rect, Rect normal_position,
                          int work_origin_x, int work_origin_y) {
  if (is_normal) return window_rect;
  return Rect{normal_position.left + work_origin_x,
              normal_position.top + work_origin_y,
              normal_position.right + work_origin_x,
              normal_position.bottom + work_origin_y};
}

enum class ShowCommand { kShowNoActivate, kRestore };

// How a minimised or maximised history window is made ready for the small
// shape: the toast must not take focus.
inline ShowCommand ShowCommandToOpenSmallWindow(bool no_activate) {
  return no_activate ? ShowCommand::kShowNoActivate : ShowCommand::kRestore;
}

// ---- Putting the history window back without leaving it on screen (W5) ----

constexpr uintptr_t kWindowVisibleStyle = 0x10000000;  // WS_VISIBLE

// The style to write back over the picker's or the toast's: the saved one
// (StyleForRestore), but with the WS_VISIBLE the window has now. Only
// ShowWindow and SetWindowPos put a window on screen or take it off; writing
// the style only flips the bit, and Windows goes by the bit from then on. A
// window on screen whose bit is cleared stays on screen, but gets no paint and
// no input, and SW_HIDE does nothing to it. That was W5: after a pick with the
// history window hidden, the picker's last picture stayed on screen, frozen,
// in the history window's frame and size. The saved style has no WS_VISIBLE
// exactly when the history window was hidden.
inline uintptr_t RestoredStyle(uintptr_t saved_style, uintptr_t current_style) {
  return (StyleForRestore(saved_style) & ~kWindowVisibleStyle) |
         (current_style & kWindowVisibleStyle);
}

// What putting the history window back needs from Windows (picker_bridge.cpp
// supplies it).
class RestorePlatform {
 public:
  virtual ~RestorePlatform() = default;
  // GWL_STYLE as it is now.
  virtual uintptr_t Style() = 0;
  // Writes GWL_STYLE, then the saved GWL_EXSTYLE.
  virtual void SetStyles(uintptr_t style) = 0;
  // Moves the window to the saved rectangle with its new frame, without
  // activating it. Never shows or hides it.
  virtual void MoveToSaved() = 0;
  // The show command for [show]; kHide is SW_HIDE.
  virtual void Show(RestoreShow show) = 0;
};

// The restore takes the picker or the toast off the screen: the history
// window ends hidden, or minimised to its taskbar button.
inline bool TakesPickerOffScreen(RestoreShow show) {
  return show == RestoreShow::kHide ||
         show == RestoreShow::kMinimizedNoActivate;
}

// Puts the history window's style and rectangle back over the picker or the
// toast, then shows it as [show] (DecideRestoreShow) says. A window that is not
// to come back on screen (it ends hidden, or minimised to its taskbar button)
// is hidden first, while Windows still knows the picker or the toast is on
// screen: so it really goes, and the history frame and size are never seen
// (W5; R2 for the minimised one). The style is written after that, with the
// bit the window then has (RestoredStyle), and the rectangle is set while it
// is hidden. A minimised one is then shown minimised: the saved extended style
// gives its taskbar button back, and un-minimising puts it at the saved
// rectangle (Windows keeps the rectangle a normal window has when it is
// minimised as its restore position). A window that comes back on screen gets
// its style, its rectangle, then its show command.
inline void RunRestore(RestorePlatform& p, uintptr_t saved_style,
                       RestoreShow show) {
  const bool hide_first = TakesPickerOffScreen(show);
  if (hide_first) p.Show(RestoreShow::kHide);
  p.SetStyles(RestoredStyle(saved_style, p.Style()));
  p.MoveToSaved();
  if (show != RestoreShow::kHide) p.Show(show);
}

// Esc. [show] is how the history window comes back (DecideRestoreShow with
// the ClosePlan); [target] is the window to give the focus back to, 0 for
// none. [activate] brings it to the front; [put_away] is LeavePicker.
//
// When the restore takes the picker off the screen, the picker would be the
// active window as it goes, and Windows would hand the activation to a window
// of its own choosing; SetForegroundWindow afterwards would come from a
// process no longer in front, and could be refused (E1, as W7 for a paste).
// So the window is activated first, while the picker is still the foreground
// window, and the picker, no longer active, then goes without handing
// anything on. When the history window comes back on screen instead, nothing
// hides it or takes its activation, so the picker is still the foreground
// window after the restore; the window is activated after it, and so ends in
// front of the history window (activated first, it could end behind it, as
// the restore moves the history window above the other windows).
template <typename Activate, typename PutAway>
void RunClose(RestoreShow show, uintptr_t target, Activate activate,
              PutAway put_away) {
  const bool first = target != 0 && TakesPickerOffScreen(show);
  if (first) activate(target);
  put_away();
  if (target != 0 && !first) activate(target);
}

// ---- Scale of a monitor (W2) ----

// 96 dpi is 1.0. 0 means "unknown".
inline double ScaleFromDpi(unsigned dpi) {
  return dpi == 0 ? 1.0 : static_cast<double>(dpi) / 96.0;
}

// ---- The window's minimum size (WM_GETMINMAXINFO, reviewer F2) ----

// The history window's minimum, in points; the Mac window has the same one
// (lib/window/window_manager_port.dart).
constexpr double kHistoryMinWidth = 360;
constexpr double kHistoryMinHeight = 400;

struct TrackSize {
  int width, height;
};

// The smallest the whole window may be made, in pixels at [scale], for
// MINMAXINFO.ptMinTrackSize: the history window's minimum, or none (0 x 0)
// while the picker or the toast shows ([small_shape]), as both are smaller.
inline TrackSize MinTrackSize(bool small_shape, double scale) {
  if (small_shape) return TrackSize{0, 0};
  return TrackSize{static_cast<int>(std::lround(kHistoryMinWidth * scale)),
                   static_cast<int>(std::lround(kHistoryMinHeight * scale))};
}

// ---- Ctrl+V ----

constexpr uint32_t kVkControl = 0x11;  // VK_CONTROL
constexpr uint32_t kVkV = 0x56;        // 'V'

// One key event for SendInput: the virtual key, the scan code of the key that
// makes it (0: none), and whether it is the key going up.
struct KeyEvent {
  uint32_t vk;
  uint16_t scan;
  bool up;
};

// Ctrl down, V down, V up, Ctrl up.
inline std::vector<KeyEvent> PasteKeys(uint16_t ctrl_scan, uint16_t v_scan) {
  return {{kVkControl, ctrl_scan, false},
          {kVkV, v_scan, false},
          {kVkV, v_scan, true},
          {kVkControl, ctrl_scan, true}};
}

// The key-ups owed when SendInput put only the first [inserted] of [keys]
// into the input stream: one for each key that went down and not up, the
// last pressed first. A key left down stays down for the whole system. A
// count below 0 is read as none in, one above the size as all in.
inline std::vector<KeyEvent> KeysToRelease(const std::vector<KeyEvent>& keys,
                                           int inserted) {
  std::vector<KeyEvent> down;
  for (int i = 0; i < inserted && i < static_cast<int>(keys.size()); i++) {
    const KeyEvent& key = keys[i];
    if (!key.up) {
      down.push_back(key);
      continue;
    }
    for (auto it = down.begin(); it != down.end(); ++it) {
      if (it->vk == key.vk) {
        down.erase(it);
        break;
      }
    }
  }
  std::vector<KeyEvent> owed;
  for (auto it = down.rbegin(); it != down.rend(); ++it) {
    owed.push_back({it->vk, it->scan, true});
  }
  return owed;
}

// ---- The paste trace (W7, third round) ----
//
// What one paste did, step by step, for Kusunga's log (lib/log/app_log.dart,
// debug builds): a step and one number each, never text, a window handle or
// an app. Times are milliseconds from the start of the flow unless a step
// says otherwise; -1 is "never" or "not at all". A step appears at most once,
// in this order; the result and the time are always last.
enum class TraceStep {
  kWrite,           // ms the clipboard write took; -1 it failed
  kActivate,        // 1 SetForegroundWindow was taken, 0 refused, -1 no target
  kHide,            // the picker was hidden
  kLevel,           // 0 send, 1 an administrator window, 2 level unknown
  kFront,           // the target was first in front
  kFocus,           // it was first ready: active, with a focus window
  kFocusMoves,      // times its focus window changed or went before it held
  kSteady,          // the same focus window had held for kFocusSettleMs
  kFocusOnFrame,    // 1 the focus that held is the target itself, 0 inside it
  kModifiers,       // ms waited for the modifiers; -1 still down at the end
  kWatcher,         // ms Kusunga's watcher took to read the pick; -1 unread
  kClipboard,       // ms waited for a free clipboard; -1 still open at the end
  kClipboardError,  // Windows' error when OpenClipboard last failed
  kFocusState,      // the last look at the focus (FocusState)
  kSent,            // key events SendInput took, of 4
  kSendError,       // Windows' error when it took fewer
  kResult,          // the answer (PasteResult, as its number)
  kEnd,             // the answer was ready
};

// The log codes (lib/log/app_log.dart, LogCode).
inline const char* TraceStepName(TraceStep step) {
  switch (step) {
    case TraceStep::kWrite:
      return "pasteTraceWrite";
    case TraceStep::kActivate:
      return "pasteTraceActivate";
    case TraceStep::kHide:
      return "pasteTraceHide";
    case TraceStep::kLevel:
      return "pasteTraceLevel";
    case TraceStep::kFront:
      return "pasteTraceFront";
    case TraceStep::kFocus:
      return "pasteTraceFocus";
    case TraceStep::kFocusMoves:
      return "pasteTraceFocusMoves";
    case TraceStep::kSteady:
      return "pasteTraceSteady";
    case TraceStep::kFocusOnFrame:
      return "pasteTraceFocusOnFrame";
    case TraceStep::kModifiers:
      return "pasteTraceModifiers";
    case TraceStep::kWatcher:
      return "pasteTraceWatcher";
    case TraceStep::kClipboard:
      return "pasteTraceClipboard";
    case TraceStep::kClipboardError:
      return "pasteTraceClipboardError";
    case TraceStep::kFocusState:
      return "pasteTraceFocusState";
    case TraceStep::kSent:
      return "pasteTraceSent";
    case TraceStep::kSendError:
      return "pasteTraceSendError";
    case TraceStep::kResult:
      return "pasteTraceResult";
    case TraceStep::kEnd:
      break;
  }
  return "pasteTraceEnd";
}

struct TraceEntry {
  TraceStep step;
  int value;
};

// Adds a step to [trace], if there is one.
inline void AddStep(std::vector<TraceEntry>* trace, TraceStep step,
                    int value) {
  if (trace != nullptr) trace->push_back({step, value});
}

// ---- The paste flow ----

// What the flow needs from Windows. Window handles are plain numbers here.
class PastePlatform {
 public:
  virtual ~PastePlatform() = default;
  // Puts the text (UTF-8) on the clipboard with our own marker format.
  virtual bool WriteClipboard(const std::string& text) = 0;
  // Hides the picker and puts the history window back (RunRestore). With a
  // target, it comes after Activate (W7).
  virtual void HidePicker() = 0;
  // The window exists and is not one of ours.
  virtual bool IsUsableTarget(uintptr_t window) = 0;
  // SetForegroundWindow on the window; called while the picker is still the
  // foreground window, and never hides or moves the picker itself (W7).
  // True if Windows took the call (for the paste trace only).
  virtual bool Activate(uintptr_t window) = 0;
  // GetForegroundWindow: the window counts as in front once it is active,
  // which can be before its own thread has put its keyboard focus back.
  virtual uintptr_t Foreground() = 0;
  // GetGUIThreadInfo for the foreground thread, whose input queue gets the
  // keys (reviewer M1): its active window and the window with the keyboard
  // focus (0 for none). False if it fails. Keys sent while there is no focus
  // window go to the active window as WM_SYSKEYDOWN, which no app takes as a
  // paste (W7).
  virtual bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) = 0;
  // The RID of the integrity level, 0 if it cannot be read.
  virtual uint32_t OwnIntegrity() = 0;
  virtual uint32_t TargetIntegrity(uintptr_t window) = 0;
  // Ctrl, Shift, Alt or Win is held down right now.
  virtual bool ModifiersDown() = 0;
  // Kusunga's own clipboard watcher reads the change the flow made now, as
  // WM_CLIPBOARDUPDATE would have it do once the flow returns. True if it
  // opened the clipboard to read it; false if it opened nothing: no change,
  // Kusunga's own change (a snippet), capture paused, or the clipboard locked
  // (reviewer C1).
  virtual bool ReadClipboardChange() = 0;
  // No window has the clipboard open: OpenClipboard succeeds (it is closed
  // again at once). [error] gets the Windows error when it fails.
  virtual bool ClipboardFree(uint32_t* error) = 0;
  // The scan code of the key that makes [vk] (MapVirtualKeyW,
  // MAPVK_VK_TO_VSC); 0 if there is none.
  virtual uint16_t ScanCode(uint32_t vk) = 0;
  // SendInput: how many of the [count] events went in. [error] gets the
  // Windows error when fewer did.
  virtual int SendKeys(const KeyEvent* keys, int count, uint32_t* error) = 0;
  virtual void Sleep(int ms) = 0;
  virtual int NowMs() = 0;
};

enum class PasteResult {
  kPasted,
  kNoPermission,  // Mac only
  kFocusTimeout,
  kTargetGone,
  kTargetElevated,
  kCopyOnly,
  kFailed,
};

// The names Dart expects (lib/picker/channel_picker_port.dart).
inline const char* PasteResultName(PasteResult r) {
  switch (r) {
    case PasteResult::kPasted:
      return "pasted";
    case PasteResult::kNoPermission:
      return "noPermission";
    case PasteResult::kFocusTimeout:
      return "focusTimeout";
    case PasteResult::kTargetGone:
      return "targetGone";
    case PasteResult::kTargetElevated:
      return "targetElevated";
    case PasteResult::kCopyOnly:
      return "copyOnly";
    case PasteResult::kFailed:
      break;
  }
  return "failed";
}

constexpr int kFocusTimeoutMs = 500;
constexpr int kFocusSettleMs = 100;
constexpr int kModifierTimeoutMs = 300;
constexpr int kClipboardTimeoutMs = 200;
constexpr int kPollMs = 10;

// The milliseconds from [from] to [to], two NowMs() readings. NowMs() counts
// in 31 bits (GetTickCount64's low bits, picker_bridge.cpp) and wraps to 0
// every 24.8 days: the difference stays right across the wrap. A plain
// subtraction went hugely negative there, and a wait whose condition stayed
// false never ended.
inline int Elapsed(int from, int to) {
  return static_cast<int>(
      (static_cast<uint32_t>(to) - static_cast<uint32_t>(from)) & 0x7FFFFFFFu);
}

template <typename Condition>
bool WaitUntil(PastePlatform& p, int limit_ms, Condition condition) {
  const int start = p.NowMs();
  for (;;) {
    if (condition()) return true;
    if (Elapsed(start, p.NowMs()) >= limit_ms) return false;
    p.Sleep(kPollMs);
  }
}

// What one look at the target's keyboard focus found. The numbers are what
// the paste trace logs.
enum class FocusState {
  kReady = 0,         // in front and active, with a focus window
  kNotInFront = 1,    // GetForegroundWindow names another window, or none
  kNoThreadInfo = 2,  // GetGUIThreadInfo failed
  kOtherActive = 3,   // the foreground thread's active window is another one
  kNoFocus = 4,       // no focus window
  // Only from the check right before sending: ready, but with another focus
  // window than the one that held still.
  kMoved = 5,
  // Only from the wait for the focus to hold still: a focus window at the
  // last look, but none held still by the time-out (reviewer C2).
  kNeverHeld = 6,
  // Only from the check right before sending: ready, but a modifier key is
  // down again (reviewer R2).
  kModifierDown = 7,
};

// One look: the target is in front (GetForegroundWindow) and is the active
// window of the foreground thread, which has a focus window (reviewer M1).
// [focus] gets that window when the state is kReady, 0 otherwise.
inline FocusState LookAtFocus(PastePlatform& p, uintptr_t target,
                              uintptr_t* focus) {
  *focus = 0;
  if (p.Foreground() != target) return FocusState::kNotInFront;
  uintptr_t active = 0;
  uintptr_t window = 0;
  if (!p.ForegroundFocus(&active, &window)) return FocusState::kNoThreadInfo;
  if (active != target) return FocusState::kOtherActive;
  if (window == 0) return FocusState::kNoFocus;
  *focus = window;
  return FocusState::kReady;
}

// How the focus wait went. The times are for the paste trace, in ms from the
// [from] WaitForSteadyFocus is given; -1 never.
struct FocusWatch {
  uintptr_t focus = 0;  // the focus window that held still
  int front_ms = -1;    // the target was first in front
  int seen_ms = -1;     // it was first ready
  int steady_ms = -1;   // its focus window had held still
  int moves = 0;        // the focus window changed or went before it held
  FocusState last = FocusState::kNotInFront;  // the last look
};

// Waits for the target to be ready (LookAtFocus) within kFocusTimeoutMs, and
// then for the same focus window to hold for kFocusSettleMs, at every look
// (W7, third round). A look that finds no focus, or another focus window,
// starts the hold again. False if the target was not ready in time, or did
// not hold still by kFocusTimeoutMs + kFocusSettleMs.
inline bool WaitForSteadyFocus(PastePlatform& p, uintptr_t target, int from,
                               FocusWatch* watch) {
  const int start = p.NowMs();
  uintptr_t held = 0;
  int held_since = 0;
  for (;;) {
    uintptr_t focus = 0;
    watch->last = LookAtFocus(p, target, &focus);
    const int now = p.NowMs();
    if (watch->front_ms < 0 && watch->last != FocusState::kNotInFront) {
      watch->front_ms = Elapsed(from, now);
    }
    if (watch->last == FocusState::kReady) {
      if (watch->seen_ms < 0) watch->seen_ms = Elapsed(from, now);
      if (focus != held) {
        if (held != 0) watch->moves++;
        held = focus;
        held_since = now;
      }
      if (Elapsed(held_since, now) >= kFocusSettleMs) {
        watch->focus = held;
        watch->steady_ms = Elapsed(from, now);
        return true;
      }
    } else if (held != 0) {
      watch->moves++;
      held = 0;
    }
    const int limit = watch->seen_ms >= 0 ? kFocusTimeoutMs + kFocusSettleMs
                                          : kFocusTimeoutMs;
    if (Elapsed(start, now) >= limit) return false;
    p.Sleep(kPollMs);
  }
}

// Write the text, bring the remembered window back while the picker is still
// the foreground window, then hide the picker. In copy-only mode that is all:
// with no keys to send there is no focus to wait for (reviewer L2). An
// administrator window (or one whose level is unknown) gets no keys whatever
// its focus, so that is decided next, before any wait (reviewer L3).
// Otherwise wait for the window to be in front with a keyboard focus window
// (seen within 500 ms) and for that focus window to hold still for 100 ms (600
// ms in all at most). Ctrl+V goes out only then, once the picker's modifier
// keys are released (up to 300 ms more, otherwise copy only), Kusunga's own
// clipboard watcher has read the pick, and no window has the clipboard open
// (up to 200 ms more, otherwise copy only). Right before sending the window
// must still be in front with the same focus window, and no modifier key may
// be down: one pressed since the wait (Alt, Shift) would make the app read
// Ctrl+Alt+V or Ctrl+Shift+V, so that is copy only too (reviewer R2). Never
// sends into our own window or into any window that is not in front.
//
// Why the window is activated before the picker hides (W7): hiding the active
// window makes Windows activate another window of its own choosing (SW_HIDE),
// and the foreground goes with it. The window then got its activation from
// that hand-off, and SetForegroundWindow from a process that is no longer in
// front could be refused, so the paste depended on what Windows happened to
// pick. Asked for while the picker is in front, the activation is allowed (the
// foreground process may set the foreground window) and is the only one; the
// picker is then no longer the active window, so hiding it activates nothing
// else. With no text or no target there is nothing to hand the focus to: the
// picker hides, and Windows picks the next window.
//
// Why the focus is checked too (W7): GetForegroundWindow names the window as
// soon as it is active, before its own thread may have put its keyboard focus
// back. A Ctrl+V sent then reaches no focus window and is lost, while the
// flow would say "pasted" and show no toast.
//
// Why the focus must hold still (W7, third round): an app whose focus belongs
// to a window inside it (Windows 11 Notepad's XAML island, a UWP app's
// CoreWindow) gets it back in two steps. Its frame takes the focus as it
// activates (DefWindowProc on WM_ACTIVATE), and the app moves it inside a
// moment later; a focus can also go and come back before it stays.
// GetGUIThreadInfo names a focus window all along, but keys that reach the
// frame, or arrive in a gap, are no paste: one look that saw a focus window
// was not enough, the flow said "pasted" and no toast showed. The same focus
// window for 100 ms is taken as the app having settled.
//
// Why the clipboard must be free (W7, third round): the app pastes by opening
// the clipboard as it reads Ctrl+V, and that fails while another window has
// it open. Kusunga's own watcher runs on this thread: it read a history pick
// (WM_CLIPBOARDUPDATE) only once the flow returned, just as the keys
// arrived, and could hold the clipboard while the app tried to paste. (A
// snippet's change it skips unread.) Other apps that watch the clipboard
// read the change as soon as it is made; the waits above usually give them
// the time, and the check covers the rest.
//
// Why SendInput's answer is read (W7, third round): it says how many of the
// four key events went in, in order, and the rest never arrive. Unread, a
// Ctrl+V that did not go in was "pasted" with no toast, and a Ctrl that went
// down and not up stayed down. The keys carry their scan codes, as a real
// keyboard's do, for apps that read them.
//
// With [trace], each step is added to it as it happens (TraceStep): numbers
// only, the same flow with or without it.
inline PasteResult RunPaste(PastePlatform& p, const std::string& text,
                            uintptr_t target, bool post,
                            std::vector<TraceEntry>* trace = nullptr) {
  const int start = p.NowMs();
  const auto answer = [&](PasteResult result) {
    AddStep(trace, TraceStep::kResult, static_cast<int>(result));
    AddStep(trace, TraceStep::kEnd, Elapsed(start, p.NowMs()));
    return result;
  };
  const bool written = p.WriteClipboard(text);
  AddStep(trace, TraceStep::kWrite, written ? Elapsed(start, p.NowMs()) : -1);
  const bool has_target = written && target != 0 && p.IsUsableTarget(target);
  int activated = -1;
  if (has_target) activated = p.Activate(target) ? 1 : 0;
  AddStep(trace, TraceStep::kActivate, activated);
  p.HidePicker();
  AddStep(trace, TraceStep::kHide, Elapsed(start, p.NowMs()));
  if (!written) return answer(PasteResult::kFailed);
  if (!has_target) return answer(PasteResult::kTargetGone);
  if (!post) return answer(PasteResult::kCopyOnly);

  const SendDecision level =
      DecideSend(p.OwnIntegrity(), p.TargetIntegrity(target));
  AddStep(trace, TraceStep::kLevel,
          level == SendDecision::kSend       ? 0
          : level == SendDecision::kElevated ? 1
                                             : 2);
  switch (level) {
    case SendDecision::kElevated:
      return answer(PasteResult::kTargetElevated);
    case SendDecision::kUnknown:
      return answer(PasteResult::kCopyOnly);
    case SendDecision::kSend:
      break;
  }

  FocusWatch watch;
  const bool steady = WaitForSteadyFocus(p, target, start, &watch);
  AddStep(trace, TraceStep::kFront, watch.front_ms);
  AddStep(trace, TraceStep::kFocus, watch.seen_ms);
  AddStep(trace, TraceStep::kFocusMoves, watch.moves);
  AddStep(trace, TraceStep::kSteady, watch.steady_ms);
  if (!steady) {
    // Ready at the last look is not why it timed out: no focus window held
    // still (reviewer C2).
    const FocusState why = watch.last == FocusState::kReady
                               ? FocusState::kNeverHeld
                               : watch.last;
    AddStep(trace, TraceStep::kFocusState, static_cast<int>(why));
    return answer(PasteResult::kFocusTimeout);
  }
  AddStep(trace, TraceStep::kFocusOnFrame, watch.focus == target ? 1 : 0);

  // A modifier still down after 300 ms: the app would see Ctrl+Shift+V, so no
  // keys are sent. The text stays on the clipboard (lead decision).
  const int modifiers_from = p.NowMs();
  if (!WaitUntil(p, kModifierTimeoutMs, [&] { return !p.ModifiersDown(); })) {
    AddStep(trace, TraceStep::kModifiers, -1);
    return answer(PasteResult::kCopyOnly);
  }
  AddStep(trace, TraceStep::kModifiers, Elapsed(modifiers_from, p.NowMs()));
  // Kusunga's watcher reads the pick now; then no window may have the
  // clipboard open. Still open after 200 ms: the app could not paste, so no
  // keys are sent.
  const int watcher_from = p.NowMs();
  const bool read = p.ReadClipboardChange();
  AddStep(trace, TraceStep::kWatcher,
          read ? Elapsed(watcher_from, p.NowMs()) : -1);
  const int clipboard_from = p.NowMs();
  uint32_t clipboard_error = 0;
  const bool free = WaitUntil(p, kClipboardTimeoutMs, [&] {
    return p.ClipboardFree(&clipboard_error);
  });
  AddStep(trace, TraceStep::kClipboard,
          free ? Elapsed(clipboard_from, p.NowMs()) : -1);
  if (clipboard_error != 0) {
    AddStep(trace, TraceStep::kClipboardError,
            static_cast<int>(clipboard_error));
  }
  if (!free) return answer(PasteResult::kCopyOnly);

  uintptr_t focus = 0;
  FocusState state = LookAtFocus(p, target, &focus);
  if (state == FocusState::kReady && focus != watch.focus) {
    state = FocusState::kMoved;
  }
  if (state == FocusState::kReady && p.ModifiersDown()) {
    state = FocusState::kModifierDown;
  }
  AddStep(trace, TraceStep::kFocusState, static_cast<int>(state));
  if (state == FocusState::kModifierDown) {
    return answer(PasteResult::kCopyOnly);
  }
  if (state != FocusState::kReady) return answer(PasteResult::kFocusTimeout);

  const std::vector<KeyEvent> keys =
      PasteKeys(p.ScanCode(kVkControl), p.ScanCode(kVkV));
  const int count = static_cast<int>(keys.size());
  uint32_t error = 0;
  const int inserted =
      std::max(0, std::min(count, p.SendKeys(keys.data(), count, &error)));
  AddStep(trace, TraceStep::kSent, inserted);
  if (inserted < count) {
    AddStep(trace, TraceStep::kSendError, static_cast<int>(error));
    // One release call. If Windows refuses it too (its input blocked), the
    // key stays down until the user next presses it; a retry would help only
    // while the block is brief (a Later line in docs/PLAN.md).
    const std::vector<KeyEvent> owed = KeysToRelease(keys, inserted);
    if (!owed.empty()) {
      uint32_t release_error = 0;
      p.SendKeys(owed.data(), static_cast<int>(owed.size()), &release_error);
    }
  }
  // Ctrl down and V down went in: the app has its Ctrl+V. Fewer: no paste,
  // the text stays on the clipboard and the "Copied" toast shows.
  return answer(inserted >= 2 ? PasteResult::kPasted : PasteResult::kCopyOnly);
}

}  // namespace kusunga

#endif  // RUNNER_PICKER_POLICY_H_
