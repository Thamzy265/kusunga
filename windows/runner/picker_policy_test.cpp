// Tests for picker_policy.h: the rules of the Windows picker (shortcut keys,
// placement, the paste flow with its focus and administrator checks). No
// Windows dependencies, so this builds anywhere (see
// tool/test_windows_policy.sh). It is not part of the Windows build.
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <utility>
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

// A pretend Windows: time moves only when the flow sleeps.
class FakePlatform : public PastePlatform {
 public:
  std::vector<std::string> log;
  int now = 0;
  bool write_ok = true;
  uintptr_t foreground = 100;
  bool target_usable = true;
  int front_after_ms = 20;  // -1: never
  int activated_at = -1;
  int steal_at_ms = -1;
  int modifiers_until_ms = -1;  // -1 none, INT32_MAX forever
  uint32_t own_level = kMediumRid;
  uint32_t target_level = kMediumRid;

  bool WriteClipboard(const std::string& text) override {
    log.push_back("write");
    written = text;
    return write_ok;
  }
  void HidePicker() override { log.push_back("hide"); }
  bool IsUsableTarget(uintptr_t) override { return target_usable; }
  bool Activate(uintptr_t) override {
    log.push_back("activate");
    activated_at = now;
    return true;
  }
  uintptr_t Foreground() override {
    if (activated_at >= 0 && front_after_ms >= 0 &&
        now >= activated_at + front_after_ms && foreground != 300) {
      foreground = 200;
    }
    if (steal_at_ms >= 0 && now >= steal_at_ms) foreground = 300;
    return foreground;
  }
  // The focus comes back with the activation here, on the window itself
  // (FakeDesktop tests a late focus, W7).
  bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override {
    *active = foreground;
    *focus = foreground;
    return true;
  }
  uint32_t OwnIntegrity() override { return own_level; }
  uint32_t TargetIntegrity(uintptr_t) override { return target_level; }
  bool ModifiersDown() override {
    return modifiers_until_ms >= 0 && now < modifiers_until_ms;
  }
  bool ReadClipboardChange() override { return false; }
  bool ClipboardFree(uint32_t*) override { return true; }
  uint16_t ScanCode(uint32_t) override { return 0; }
  int SendKeys(const KeyEvent*, int count, uint32_t*) override {
    log.push_back("send@" + std::to_string(now));
    return count;
  }
  void Sleep(int ms) override { now += ms; }
  int NowMs() override { return now; }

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
  bool Did(const char* what) const {
    for (const auto& l : log)
      if (l == what) return true;
    return false;
  }
  std::string written;
};

// Window styles (winuser.h).
constexpr uintptr_t kStyleVisible = 0x10000000;     // WS_VISIBLE
constexpr uintptr_t kStyleMinimize = 0x20000000;    // WS_MINIMIZE
constexpr uintptr_t kStyleMaximize = 0x01000000;    // WS_MAXIMIZE
constexpr uintptr_t kStylePopup = 0x80000000;       // WS_POPUP
constexpr uintptr_t kStyleOverlapped = 0x00CF0000;  // WS_OVERLAPPEDWINDOW

// A pretend window for putting the history window back (W5), with the Windows
// rule behind that bug. Only ShowWindow (or SetWindowPos with SWP_SHOWWINDOW
// or SWP_HIDEWINDOW) puts a window on screen or takes it off. Writing the
// style only flips WS_VISIBLE: the screen keeps showing what it showed, and
// Windows goes by the bit from then on. So a window on screen whose bit is
// cleared gets no paint and no input, and SW_HIDE does nothing to it.
class FakeRestoreWindow : public RestorePlatform {
 public:
  explicit FakeRestoreWindow(uintptr_t start_style)
      : style(start_style), on_screen((start_style & kStyleVisible) != 0) {}

  uintptr_t style;
  bool on_screen;
  // The window took the history frame and size while on screen.
  bool moved_on_screen = false;
  // The style SetStyles wrote.
  uintptr_t written = 0;
  std::vector<std::string> log;

  uintptr_t Style() override { return style; }
  void SetStyles(uintptr_t new_style) override {
    log.push_back("style");
    written = new_style;
    style = new_style;
  }
  void MoveToSaved() override {
    log.push_back("move");
    if (on_screen) moved_on_screen = true;
  }
  void Show(RestoreShow show) override {
    if (show == RestoreShow::kHide) {
      log.push_back("hide");
      if ((style & kStyleVisible) == 0) return;  // hidden already, to Windows
      style &= ~kStyleVisible;
      on_screen = false;
    } else {
      log.push_back("show");
      style |= kStyleVisible;
      on_screen = true;
    }
  }
  // Windows and the screen agree on whether the window shows.
  bool Agrees() const { return on_screen == ((style & kStyleVisible) != 0); }
};

// A pretend desktop for the paste's focus hand-off (W7), with the Windows
// rules behind that bug (Microsoft Learn, SetForegroundWindow and ShowWindow;
// Raymond Chen, "Why does calling SetForegroundWindow immediately followed by
// GetForegroundWindow not return the same window back?", 2016, and "Be
// careful that your splash screen doesn't squander the foreground love",
// 2010):
//  1. Hiding the active window activates another window ("SW_HIDE: Hides the
//     window and activates another window"). Windows picks it from the Z
//     order, and the foreground goes with it to that window's process.
//     Hiding a window that is not the active one activates nothing.
//  2. The foreground process may set the foreground window. Another process
//     may be refused (unless there is no foreground window at all): the
//     window does not come forward, and its taskbar button flashes instead.
//  3. The foreground input queue changes at once, but the window activates a
//     little later, in its own thread; until then GetForegroundWindow returns
//     no window. GetForegroundWindow names the window as soon as it is
//     active; its keyboard focus is put back by its own thread, which can
//     take longer (GetGUIThreadInfo shows it: hwndFocus).
//  4. Ctrl+V goes to the window in front when it is sent, to the window that
//     has the keyboard focus. With no focus window the keys go to the active
//     window as WM_SYSKEYDOWN, which no app takes as a paste: they are lost.
//  5. A window that activates comes to the top of the windows that are not
//     always on top; so does the history window when it is put back on
//     screen (SetWindowPos with HWND_NOTOPMOST). The later one is in front.
//  6. The keys go to the foreground input queue (rule 4). GetGUIThreadInfo
//     reads the input queue of the thread it is given: its active window and
//     the window with the keyboard focus, none while that queue is not the
//     foreground one; with idThread 0, the foreground thread's. It fails for
//     a thread that has no input queue (Microsoft Learn, GetGUIThreadInfo).
//     GetWindowThreadProcessId names the thread that created the window,
//     except for a console window in the Windows Console Host (cmd or
//     PowerShell, not in Windows Terminal): conhost creates it on its own
//     thread, which gets its keys, but names the console's client process
//     and thread as its owner (SetConsoleWindowOwner, microsoft/terminal
//     src/interactivity/win32/windowio.cpp). The client's thread has no
//     window and no input queue. The focus window need not be the active
//     window itself: it can be a child of it (a XAML island's input site), or
//     a window of another thread that shares its queue (a UWP app's
//     CoreWindow inside the ApplicationFrameWindow that ApplicationFrameHost
//     creates).
//  7. An app whose keyboard focus belongs to a window inside it (a XAML
//     island's input site, as in Windows 11 Notepad; a UWP app's
//     CoreWindow) can get it back in two steps: when the window activates,
//     DefWindowProc puts the focus on the window itself (WM_ACTIVATE,
//     Microsoft Learn, "Keyboard Input Overview"), and the app moves it
//     inside a little later, in its own time. GetGUIThreadInfo shows a focus
//     window all along, but keys that reach the frame are not a paste: they
//     are lost. A focus can also go and come back a few times before it
//     stays. The app reads the keys a moment after they are sent, and they go
//     to the window that has the focus then (rule 4).
//  8. SendInput puts the events into the input stream in order and returns
//     how many went in; 0 when the input was blocked by another thread, and
//     GetLastError says why (Microsoft Learn, SendInput). The rest never
//     arrive: a key that went down and not up stays down for the whole
//     system. The app has its Ctrl+V once V goes down while Ctrl is down. An
//     app may read a key's scan code (WM_KEYDOWN's lParam, raw input) and
//     ignore a key that has none, which no real keyboard sends.
//  9. One window at a time may have the clipboard open: OpenClipboard fails
//     while another window has it, with ERROR_ACCESS_DENIED (Microsoft
//     Learn, OpenClipboard). Windows posts WM_CLIPBOARDUPDATE to every
//     listener after a change. Kusunga's watcher is one: it handles the
//     message on Kusunga's thread once the paste flow returns, and opens the
//     clipboard for a moment to read the pick, unless the change is a
//     snippet's, which it skips unread (OwnClipboardChanges). Other apps
//     (Windows' clipboard history, another clipboard manager) can hold it
//     open for a while too. An app pastes by opening the clipboard as it
//     reads Ctrl+V; when that fails, nothing is pasted.
// When the user picks or presses Esc, the picker is the foreground window:
// the key or click went to it.
class FakeDesktop : public PastePlatform {
 public:
  static constexpr uintptr_t kPicker = 100;
  static constexpr uintptr_t kNotepad = 200;  // the window that was in front
  static constexpr uintptr_t kNotepadInner = 201;  // a window inside it
  static constexpr uintptr_t kOther = 300;    // another app's window

  // Threads (rule 6).
  static constexpr uint32_t kPickerThread = 1;
  static constexpr uint32_t kNotepadThread = 2;    // conhost's, for a console
  static constexpr uint32_t kOtherThread = 3;
  static constexpr uint32_t kClientThread = 4;     // a console's client (cmd)
  static constexpr uint32_t kFrameHostThread = 5;  // ApplicationFrameHost

  // What Notepad stands for (rule 6).
  enum class Kind {
    kPlain,       // a Win32 window with the focus on itself
    kXamlIsland,  // the focus on a child window: the island's input site
    kUwpFrame,    // an ApplicationFrameWindow, the focus on the CoreWindow
    kConsole,     // a console window in the Windows Console Host
  };
  // How HasKeyboardFocus picks the thread it asks GetGUIThreadInfo about.
  // kForegroundThread (idThread 0) is what picker_bridge.cpp does (the bridge
  // guard pins it). kOwnerThread, the thread GetWindowThreadProcessId names,
  // is what it did from 9f52d58 (W7) to reviewer M1; kept to show that
  // FakeDesktop sees M1.
  enum class FocusLookup { kForegroundThread, kOwnerThread };

  // The desktop, as each test sets it.
  Kind notepad_kind = Kind::kPlain;
  FocusLookup focus_lookup = FocusLookup::kForegroundThread;
  // The window Windows activates when the active picker is hidden (0: none).
  uintptr_t next_on_hide = kOther;
  // Rule 2: a call from a process that is not the foreground process is
  // refused.
  bool background_refused = true;
  // Even the foreground process is refused (the documentation allows it).
  bool refuse_all = false;
  // False: Notepad's activation never completes (a hung app).
  bool notepad_activates = true;
  // Notepad's focus comes back this long after it is active (rule 3); -1:
  // never.
  int notepad_focus_ms = 0;
  // Notepad's focus goes away at this time (absolute ms; -1: never).
  int notepad_focus_lost_at = -1;
  // Rule 7: for a XAML island or a UWP frame, the focus is on the frame for
  // this long after it is back, then moves inside (0: inside at once).
  int frame_focus_ms = 0;
  // Rule 7: times (absolute ms, from inclusive, to exclusive) when Notepad's
  // focus is gone for a moment.
  std::vector<std::pair<int, int>> focus_gaps;
  // Rule 7: for a XAML island or a UWP frame, the focus moves between the
  // frame and the window inside it every this many ms, for ever (0: it
  // settles inside after frame_focus_ms).
  int focus_flip_ms = 0;
  // Rule 7: the app reads the keys this long after they are sent.
  int key_read_ms = 0;
  int activation_ms = 15;       // rule 3
  int modifiers_until_ms = -1;  // Ctrl still held until then (Ctrl+number)
  // Rule 10: the user holds Alt or Shift from, until (absolute ms). Ctrl+V
  // sent then reaches the app as Ctrl+Alt+V or Ctrl+Shift+V: no paste
  // (reviewer R2).
  int modifier_pressed_from = -1;
  int modifier_pressed_until = -1;
  // Rule 8: SendInput takes at most this many events, one number per call
  // in turn (none left: all of them), and gives this error for the rest.
  std::vector<int> insert_limits;
  uint32_t insert_error = 5;  // ERROR_ACCESS_DENIED
  // Rule 8: the app ignores keys that have no scan code.
  bool needs_scan_codes = false;
  // Rule 9: Kusunga's clipboard watcher is listening; the flow's write is a
  // snippet's, which it skips unread.
  bool watcher = true;
  bool snippet = false;
  // Rule 9: once the flow returns, the watcher handles WM_CLIPBOARDUPDATE
  // this long after, and holds the clipboard open this long.
  int watcher_pump_ms = 1;
  int watcher_hold_ms = 3;
  // Rule 9: another app has the clipboard open from, until (absolute ms).
  int other_holds_from = -1;
  int other_holds_until = -1;
  bool write_ok = true;
  // Notepad's integrity level (an administrator window is kHighRid; 0 when it
  // cannot be read). Kusunga runs at medium.
  uint32_t notepad_level = kMediumRid;

  // What happened.
  std::vector<std::string> log;
  int now = 0;
  int hidden_at = -1;               // when the picker left the screen
  int flashes = 0;                  // refused activations (rule 2)
  uintptr_t activated_by_hide = 0;  // what Windows chose when the picker hid
  uintptr_t pasted_into = 0;        // the window that got Ctrl+V
  bool keys_lost = false;           // Ctrl+V reached no focus window (rule 4)
  bool keys_on_frame = false;       // ... or only the frame (rule 7)
  bool keys_ignored = false;        // ... or had no scan codes (rule 8)
  bool clipboard_busy = false;      // ... or met a clipboard open (rule 9)
  bool keys_with_modifier = false;  // ... or went with Alt or Shift (rule 10)
  bool history_on_screen = false;   // Esc put the history window back on screen
  std::string written;

  // The user clicks back into Notepad and presses the shortcut again: the
  // picker shows and is the foreground window, with the focus.
  void Reopen() {
    log.clear();
    hidden_at = -1;
    pasted_into = 0;
    keys_lost = false;
    keys_on_frame = false;
    keys_ignored = false;
    clipboard_busy = false;
    keys_with_modifier = false;
    change_unread_ = false;
    watcher_from_ = -1;
    watcher_until_ = -1;
    activated_by_hide = 0;
    reading_ = false;
    queue_ = kPicker;
    front_ = kPicker;
    focus_at_ = now;
    pending_ = 0;
    activated_ = 0;
  }

  bool WriteClipboard(const std::string& text) override {
    log.push_back("write");
    written = text;
    change_unread_ = watcher && write_ok;  // rule 9
    return write_ok;
  }
  void HidePicker() override {
    log.push_back("hide");
    TakeOffScreen();
  }
  // Esc's LeavePicker: the history window goes back as [show] says
  // (RunRestore). Off the screen (hidden, or minimised to its taskbar button)
  // the picker goes as HidePicker says (rule 1). Back on screen without being
  // activated, it keeps the activation it has and comes to the top of the
  // windows that are not always on top (rule 5).
  void PutAway(RestoreShow show) {
    log.push_back("put away");
    Settle();
    if (show == RestoreShow::kHide ||
        show == RestoreShow::kMinimizedNoActivate) {
      TakeOffScreen();
      return;
    }
    history_on_screen = true;
    history_top_ = ++seq_;
  }
  // Rule 5: Notepad came to the top after the history window did.
  bool NotepadInFrontOfHistory() {
    Settle();
    return notepad_top_ > history_top_;
  }
  bool IsUsableTarget(uintptr_t window) override {
    return window == kNotepad || window == kOther;
  }
  bool Activate(uintptr_t window) override {
    log.push_back("activate");
    Settle();
    activated_ = window;
    if (queue_ == window) return true;  // in front already, or about to be
    const bool allowed =
        !refuse_all && (queue_ == kPicker || queue_ == 0 || !background_refused);
    if (!allowed) {
      flashes++;
      log.push_back("flash");
      return false;
    }
    HandTo(window);
    return true;
  }
  uintptr_t Foreground() override {
    Settle();
    return front_;
  }
  // The bridge's call (rule 6): GetGUIThreadInfo for the foreground thread.
  // With kOwnerThread, for the thread GetWindowThreadProcessId names for the
  // window last activated, as the check from 9f52d58 to reviewer M1 asked.
  bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override {
    uint32_t thread = 0;
    if (focus_lookup == FocusLookup::kOwnerThread) {
      thread = WindowThread(activated_);
      if (thread == 0) return false;
    }
    return GuiThreadInfo(thread, active, focus);
  }
  // Tests only: [window] is the active window of the queue ForegroundFocus
  // reads, and that queue has a focus window.
  bool HasKeyboardFocus(uintptr_t window) {
    uintptr_t active = 0;
    uintptr_t focus = 0;
    return ForegroundFocus(&active, &focus) && active == window && focus != 0;
  }
  // Rule 6: GetWindowThreadProcessId.
  uint32_t WindowThread(uintptr_t window) const {
    if (window == kPicker) return kPickerThread;
    if (window == kOther) return kOtherThread;
    if (window != kNotepad) return 0;
    if (notepad_kind == Kind::kConsole) return kClientThread;
    if (notepad_kind == Kind::kUwpFrame) return kFrameHostThread;
    return kNotepadThread;
  }
  // Rule 6: GetGUIThreadInfo, [thread] 0 being the foreground thread. False
  // when it fails.
  bool GuiThreadInfo(uint32_t thread, uintptr_t* active, uintptr_t* focus) {
    Settle();
    const uintptr_t queue = thread == 0 ? queue_ : QueueOf(thread);
    if (queue == 0) return false;
    const bool foreground = queue == queue_;
    *active = foreground ? front_ : 0;
    *focus = foreground && front_ != 0 && Focused() ? FocusWindow() : 0;
    return true;
  }
  uint32_t OwnIntegrity() override { return kMediumRid; }
  uint32_t TargetIntegrity(uintptr_t window) override {
    return window == kNotepad ? notepad_level : kMediumRid;
  }
  bool ModifiersDown() override {
    return (modifiers_until_ms >= 0 && now < modifiers_until_ms) ||
           UserModifier();
  }
  // Rule 10: Alt or Shift is down now.
  bool UserModifier() const {
    return modifier_pressed_from >= 0 && now >= modifier_pressed_from &&
           now < modifier_pressed_until;
  }
  // Rule 9: the watcher reads the change now; the message that follows finds
  // it read. A snippet's change it skips without opening the clipboard, so
  // it says it read nothing (reviewer C1).
  bool ReadClipboardChange() override {
    if (!change_unread_) return false;
    log.push_back("watcher");
    change_unread_ = false;
    return !snippet;
  }
  bool ClipboardFree(uint32_t* error) override {
    if (!ClipboardOpenElsewhere()) return true;
    *error = 5;  // ERROR_ACCESS_DENIED
    return false;
  }
  // Rule 8: Ctrl and V on a US keyboard.
  uint16_t ScanCode(uint32_t vk) override {
    if (vk == kVkControl) return 0x1D;
    if (vk == kVkV) return 0x2F;
    return 0;
  }
  int SendKeys(const KeyEvent* keys, int count, uint32_t* error) override {
    Settle();
    bool presses = false;
    for (int i = 0; i < count; i++) presses = presses || !keys[i].up;
    log.push_back(presses ? "send" : "release");
    int inserted = count;
    if (!insert_limits.empty()) {
      inserted = std::min(count, insert_limits.front());
      insert_limits.erase(insert_limits.begin());
    }
    if (inserted < count) *error = insert_error;
    if (change_unread_) {
      // Rule 9: the flow returns now; the watcher reads the change after.
      change_unread_ = false;
      if (!snippet) {
        watcher_from_ = now + watcher_pump_ms;
        watcher_until_ = watcher_from_ + watcher_hold_ms;
      }
    }
    bool paste = false;
    for (int i = 0; i < inserted; i++) {
      const KeyEvent& key = keys[i];
      if (!key.up && key.vk == kVkV && IsDown(kVkControl)) {
        paste = true;
        with_scan_codes_ = key.scan != 0 && ctrl_scan_ != 0;
        with_modifier_ = UserModifier();  // rule 10
      }
      if (key.up) {
        down_.erase(std::remove(down_.begin(), down_.end(), key.vk),
                    down_.end());
      } else if (!IsDown(key.vk)) {
        down_.push_back(key.vk);
        if (key.vk == kVkControl) ctrl_scan_ = key.scan;
      }
    }
    if (paste) {
      sent_queue_ = queue_;
      read_at_ = now + key_read_ms;
      reading_ = true;
      if (key_read_ms == 0) Read();
    }
    return inserted;
  }
  // Rule 8: keys that went down and have not come up.
  int KeysDown() const { return static_cast<int>(down_.size()); }
  // Time goes by; keys on their way are read when their moment comes.
  void Sleep(int ms) override {
    const int end = now + ms;
    if (reading_ && read_at_ <= end) {
      if (read_at_ > now) now = read_at_;
      Read();
    }
    now = end;
  }
  int NowMs() override { return now; }
  // Tests only: lets keys still on their way arrive.
  void Finish() { Sleep(1000); }

  bool Did(const char* what) const {
    for (const auto& l : log)
      if (l == what) return true;
    return false;
  }
  // Tests only: Ctrl+V with the scan codes this desktop gives.
  int SendCtrlV() {
    const std::vector<KeyEvent> keys =
        PasteKeys(ScanCode(kVkControl), ScanCode(kVkV));
    uint32_t error = 0;
    return SendKeys(keys.data(), static_cast<int>(keys.size()), &error);
  }

 private:
  uintptr_t activated_ = 0;    // the window Activate was last called for
  bool reading_ = false;       // keys sent, not yet read by the app
  int read_at_ = 0;
  uintptr_t sent_queue_ = 0;   // the foreground queue when they were sent
  std::vector<uint32_t> down_;  // rule 8
  uint16_t ctrl_scan_ = 0;
  bool with_scan_codes_ = false;
  bool with_modifier_ = false;   // rule 10
  bool change_unread_ = false;  // rule 9: the watcher has a change to read
  int watcher_from_ = -1;       // when it holds the clipboard open
  int watcher_until_ = -1;

  // Rule 9: a window other than the flow's has the clipboard open now.
  bool ClipboardOpenElsewhere() const {
    if (other_holds_from >= 0 && now >= other_holds_from &&
        now < other_holds_until) {
      return true;
    }
    return watcher_from_ >= 0 && now >= watcher_from_ && now < watcher_until_;
  }

  bool IsDown(uint32_t vk) const {
    return std::find(down_.begin(), down_.end(), vk) != down_.end();
  }

  // The app reads the keys (rules 4 and 7).
  void Read() {
    reading_ = false;
    Settle();
    if (sent_queue_ == 0 || front_ != sent_queue_ || !Focused()) {
      keys_lost = true;  // rule 4
      return;
    }
    if (HasInnerFocus() && FocusWindow() == front_) {
      keys_lost = true;  // rule 7: the frame does not paste
      keys_on_frame = true;
      return;
    }
    if (with_modifier_) {
      keys_with_modifier = true;  // rule 10: Ctrl+Alt+V or Ctrl+Shift+V
      return;
    }
    if (needs_scan_codes && !with_scan_codes_) {
      keys_ignored = true;  // rule 8
      return;
    }
    if (ClipboardOpenElsewhere()) {
      clipboard_busy = true;  // rule 9
      return;
    }
    pasted_into = front_;
  }
  uintptr_t queue_ = kPicker;  // whose input queue is the foreground queue
  uintptr_t front_ = kPicker;  // what GetForegroundWindow returns
  int focus_at_ = 0;           // when the window in front has its focus back
  uintptr_t pending_ = 0;      // the activation on its way (rule 3)
  int pending_at_ = 0;
  int seq_ = 0;                // rule 5: the order things came to the top
  int notepad_top_ = 0;
  int history_top_ = 0;

  void TakeOffScreen() {
    if (hidden_at >= 0) return;
    hidden_at = now;
    if (queue_ != kPicker) return;  // not the active window: rule 1
    activated_by_hide = next_on_hide;
    HandTo(next_on_hide);
  }

  // The foreground queue goes to [window] now; the window activates later.
  // An activation still on its way is overtaken and never completes.
  void HandTo(uintptr_t window) {
    queue_ = window;
    front_ = 0;
    focus_at_ = -1;
    pending_ = window;
    pending_at_ = now + activation_ms;
  }
  void Settle() {
    if (pending_ == 0 || now < pending_at_) return;
    if (pending_ != kNotepad || notepad_activates) {
      front_ = pending_;
      focus_at_ = pending_at_;
      if (front_ == kNotepad) {
        focus_at_ = notepad_focus_ms < 0 ? -1 : pending_at_ + notepad_focus_ms;
        notepad_top_ = ++seq_;  // rule 5
      }
    }
    pending_ = 0;
  }
  bool Focused() const {
    if (front_ == kNotepad && notepad_focus_lost_at >= 0 &&
        now >= notepad_focus_lost_at) {
      return false;
    }
    if (front_ == kNotepad) {
      for (const auto& gap : focus_gaps) {
        if (now >= gap.first && now < gap.second) return false;  // rule 7
      }
    }
    return focus_at_ >= 0 && now >= focus_at_;
  }
  // Rule 7: Notepad's focus belongs to a window inside it.
  bool HasInnerFocus() const {
    return front_ == kNotepad && (notepad_kind == Kind::kXamlIsland ||
                                  notepad_kind == Kind::kUwpFrame);
  }
  // Rule 6: the input queue a thread reads, named by the window whose keys
  // go to it; 0 for none. ApplicationFrameHost's thread shares the queue of
  // the UWP app whose CoreWindow is inside its frame.
  uintptr_t QueueOf(uint32_t thread) const {
    switch (thread) {
      case kPickerThread:
        return kPicker;
      case kNotepadThread:
        return kNotepad;
      case kOtherThread:
        return kOther;
      case kFrameHostThread:
        return notepad_kind == Kind::kUwpFrame ? kNotepad : 0;
      default:
        return 0;  // a console's client: no input queue
    }
  }
  // Rule 6: the window with the keyboard focus in the window in front; rule
  // 7: for a while the frame itself.
  uintptr_t FocusWindow() const {
    if (HasInnerFocus()) {
      if (focus_flip_ms > 0 && focus_at_ >= 0 && now >= focus_at_) {
        return ((now - focus_at_) / focus_flip_ms) % 2 == 0 ? kNotepad
                                                            : kNotepadInner;
      }
      return now < focus_at_ + frame_focus_ms ? kNotepad : kNotepadInner;
    }
    return front_;
  }
};

// Ctrl+V as RunPaste sent it up to 6f3ddae: virtual keys only, and what
// SendInput answered was not looked at.
void SendCtrlVUnchecked(PastePlatform& p) {
  const std::vector<KeyEvent> keys = PasteKeys(0, 0);
  uint32_t error = 0;
  p.SendKeys(keys.data(), static_cast<int>(keys.size()), &error);
}

// RunPaste as it was from 7893346 (W5) to c56c36b: the picker was hidden
// before the window that had been in front was activated. Kept to show that
// FakeDesktop sees W7.
PasteResult OldOrderPaste(PastePlatform& p, const std::string& text,
                          uintptr_t target, bool post) {
  const bool written = p.WriteClipboard(text);
  p.HidePicker();
  if (!written) return PasteResult::kFailed;
  if (target == 0 || !p.IsUsableTarget(target)) return PasteResult::kTargetGone;
  p.Activate(target);
  if (!WaitUntil(p, kFocusTimeoutMs, [&] { return p.Foreground() == target; })) {
    return PasteResult::kFocusTimeout;
  }
  if (!post) return PasteResult::kCopyOnly;
  switch (DecideSend(p.OwnIntegrity(), p.TargetIntegrity(target))) {
    case SendDecision::kElevated:
      return PasteResult::kTargetElevated;
    case SendDecision::kUnknown:
      return PasteResult::kCopyOnly;
    case SendDecision::kSend:
      break;
  }
  if (!WaitUntil(p, kModifierTimeoutMs, [&] { return !p.ModifiersDown(); })) {
    return PasteResult::kCopyOnly;
  }
  if (p.Foreground() != target) return PasteResult::kFocusTimeout;
  SendCtrlVUnchecked(p);
  return PasteResult::kPasted;
}

// RunPaste as it was at 6f3ddae (W7 to reviewer L5): Ctrl+V went out at the
// first look that showed the window in front with a focus window, whichever
// window that was. Kept to show that FakeDesktop sees W7 a third time.
PasteResult OneLookPaste(PastePlatform& p, const std::string& text,
                         uintptr_t target, bool post) {
  const bool written = p.WriteClipboard(text);
  const bool has_target = written && target != 0 && p.IsUsableTarget(target);
  if (has_target) p.Activate(target);
  p.HidePicker();
  if (!written) return PasteResult::kFailed;
  if (!has_target) return PasteResult::kTargetGone;
  if (!post) return PasteResult::kCopyOnly;
  switch (DecideSend(p.OwnIntegrity(), p.TargetIntegrity(target))) {
    case SendDecision::kElevated:
      return PasteResult::kTargetElevated;
    case SendDecision::kUnknown:
      return PasteResult::kCopyOnly;
    case SendDecision::kSend:
      break;
  }
  const auto ready = [&] {
    if (p.Foreground() != target) return false;
    uintptr_t active = 0;
    uintptr_t focus = 0;
    return p.ForegroundFocus(&active, &focus) && active == target &&
           focus != 0;
  };
  if (!WaitUntil(p, kFocusTimeoutMs, ready)) return PasteResult::kFocusTimeout;
  if (!WaitUntil(p, kModifierTimeoutMs, [&] { return !p.ModifiersDown(); })) {
    return PasteResult::kCopyOnly;
  }
  if (!ready()) return PasteResult::kFocusTimeout;
  SendCtrlVUnchecked(p);
  return PasteResult::kPasted;
}

// The paste trace as the log file shows it after the time: "code number".
std::vector<std::string> TraceLines(const std::vector<TraceEntry>& trace) {
  std::vector<std::string> lines;
  for (const TraceEntry& entry : trace) {
    lines.push_back(std::string(TraceStepName(entry.step)) + " " +
                    std::to_string(entry.value));
  }
  return lines;
}

// The trace's lines are [want]; prints each line that is not.
bool SameTrace(const std::vector<TraceEntry>& trace,
               const std::vector<std::string>& want) {
  const std::vector<std::string> got = TraceLines(trace);
  for (size_t i = 0; i < got.size() || i < want.size(); i++) {
    const std::string g = i < got.size() ? got[i] : "(none)";
    const std::string w = i < want.size() ? want[i] : "(none)";
    if (g != w) {
      std::printf("  trace line %zu: \"%s\", want \"%s\"\n", i, g.c_str(),
                  w.c_str());
    }
  }
  return got == want;
}

// Every way a trace must look, whatever the flow did: each step at most once,
// in the flow's order, ending with the result and the time it took.
bool WellFormed(const std::vector<TraceEntry>& trace, PasteResult result) {
  if (trace.size() < 5) return false;
  for (size_t i = 1; i < trace.size(); i++) {
    const int step = static_cast<int>(trace[i].step);
    if (step <= static_cast<int>(trace[i - 1].step)) return false;
  }
  const TraceEntry& last = trace[trace.size() - 1];
  const TraceEntry& before = trace[trace.size() - 2];
  return before.step == TraceStep::kResult &&
         before.value == static_cast<int>(result) &&
         last.step == TraceStep::kEnd && last.value >= 0;
}

// Esc as ClosePicker did it before the E1 fix: the picker is put away
// (LeavePicker), then the window the user was in is activated. Kept to show
// that FakeDesktop sees E1.
void OldOrderClose(FakeDesktop& d, RestoreShow show, uintptr_t target) {
  d.PutAway(show);
  if (target != 0) d.Activate(target);
}

// Esc with the window always activated first, whatever the restore does.
// Kept to show why the order depends on the restore.
void AlwaysActivateFirstClose(FakeDesktop& d, RestoreShow show,
                              uintptr_t target) {
  if (target != 0) d.Activate(target);
  d.PutAway(show);
}

// Esc through RunClose, as ClosePicker does it.
void NewClose(FakeDesktop& d, RestoreShow show, uintptr_t target) {
  RunClose(
      show, target, [&d](uintptr_t window) { d.Activate(window); },
      [&d, show] { d.PutAway(show); });
}

int main() {
  // ---- shortcut keys ----
  uint32_t vk = 0;
  CHECK(ParseKey("v", &vk) && vk == 'V');
  CHECK(ParseKey("a", &vk) && vk == 'A');
  CHECK(ParseKey("z", &vk) && vk == 'Z');
  CHECK(ParseKey("0", &vk) && vk == '0');
  CHECK(ParseKey("9", &vk) && vk == '9');
  CHECK(ParseKey("f1", &vk) && vk == 0x70);
  CHECK(ParseKey("f12", &vk) && vk == 0x7B);
  CHECK(ParseKey("space", &vk) && vk == 0x20);
  for (const char* bad : {"", "V", "enter", "f13", "f0", "ab", "esc", "é", "tab"}) {
    vk = 7;
    CHECK(!ParseKey(bad, &vk));
  }
  {
    // Every allowed key is accepted and they are all different.
    std::vector<std::string> names;
    for (char c = 'a'; c <= 'z'; c++) names.push_back(std::string(1, c));
    for (char c = '0'; c <= '9'; c++) names.push_back(std::string(1, c));
    for (int n = 1; n <= 12; n++) names.push_back("f" + std::to_string(n));
    names.push_back("space");
    std::vector<uint32_t> seen;
    for (const auto& n : names) {
      uint32_t code = 0;
      CHECK(ParseKey(n, &code));
      for (uint32_t s : seen) CHECK(s != code);
      seen.push_back(code);
    }
    CHECK(names.size() == 26 + 10 + 12 + 1);
  }

  uint32_t mods = 0;
  CHECK(ParseModifiers({"ctrl", "shift"}, &mods) &&
        mods == (kModControl | kModShift));
  CHECK(ParseModifiers({"alt"}, &mods) && mods == kModAlt);
  CHECK(ParseModifiers({"meta"}, &mods) && mods == kModWin);
  CHECK(ParseModifiers({}, &mods) && mods == 0);
  CHECK(!ParseModifiers({"ctrl", "hyper"}, &mods));
  CHECK(!ParseModifiers({"Ctrl"}, &mods));
  CHECK(kModAlt == 0x1 && kModControl == 0x2 && kModShift == 0x4 &&
        kModWin == 0x8);  // the MOD_* values of RegisterHotKey

  CHECK(IsUsableShortcut(kModControl | kModShift));
  CHECK(IsUsableShortcut(kModAlt));
  CHECK(IsUsableShortcut(kModWin));
  CHECK(!IsUsableShortcut(kModShift));
  CHECK(!IsUsableShortcut(0));

  CHECK(HotKeyAnswer(HotKeyResult::kOk) == std::string("ok"));
  CHECK(HotKeyAnswer(HotKeyResult::kTaken) == std::string("taken"));
  CHECK(HotKeyAnswer(HotKeyResult::kInvalid) == std::string("invalid"));

  // ---- integrity levels ----
  CHECK(DecideSend(kMediumRid, kMediumRid) == SendDecision::kSend);
  CHECK(DecideSend(kMediumRid, kLowRid) == SendDecision::kSend);
  CHECK(DecideSend(kHighRid, kHighRid) == SendDecision::kSend);
  CHECK(DecideSend(kHighRid, kMediumRid) == SendDecision::kSend);
  CHECK(DecideSend(kMediumRid, kHighRid) == SendDecision::kElevated);
  CHECK(DecideSend(kMediumRid, kSystemRid) == SendDecision::kElevated);
  CHECK(DecideSend(kMediumRid, 0) == SendDecision::kUnknown);  // fail closed
  CHECK(DecideSend(0, kMediumRid) == SendDecision::kUnknown);

  // ---- windows that are never a paste target ----
  for (const char* shell : {"Shell_TrayWnd", "Shell_SecondaryTrayWnd",
                            "NotifyIconOverflowWindow", "TrayNotifyWnd", "#32768",
                            "Progman", "WorkerW"}) {
    CHECK(IsShellWindowClass(shell));
  }
  for (const char* app : {"Notepad", "Chrome_WidgetWin_1", "CabinetWClass", "", "shell_traywnd"}) {
    CHECK(!IsShellWindowClass(app));
  }

  // ---- placement ----
  {
    Rect work{0, 0, 1920, 1040};
    Rect f = PickerFrame(work, 1.0);
    CHECK(f.Width() == 560 && f.Height() == 420);
    CHECK(f.left + f.Width() / 2 == (work.left + work.right) / 2);
    CHECK(f.top == work.top + work.Height() / 6);
    CHECK(f.left >= work.left && f.right <= work.right && f.bottom <= work.bottom);

    Rect big{0, 0, 3840, 2080};  // a 4K screen at 200%
    Rect scaled = PickerFrame(big, 2.0);
    CHECK(scaled.Width() == 1120 && scaled.Height() == 840);
    CHECK(scaled.left >= big.left && scaled.right <= big.right &&
          scaled.bottom <= big.bottom);

    Rect small{0, 0, 700, 500};
    Rect s = PickerFrame(small, 1.0);
    CHECK(s.Width() == 630);  // 90% below 800
    CHECK(s.left >= small.left && s.right <= small.right && s.bottom <= small.bottom);

    Rect narrow{0, 0, 380, 600};
    CHECK(PickerFrame(narrow, 1.0).Width() == 360);

    Rect second{1920, -200, 3840, 880};
    Rect on_second = PickerFrame(second, 1.0);
    CHECK(on_second.left + on_second.Width() / 2 == (second.left + second.right) / 2);

    Rect tiny{0, 0, 1000, 200};  // shorter than the 240 point minimum
    Rect t = PickerFrame(tiny, 1.0);
    CHECK(t.Height() <= 200 && t.top >= 0 && t.bottom <= 200);

    Rect short_screen{0, 0, 1000, 400};
    Rect sh = PickerFrame(short_screen, 1.0);
    CHECK(sh.Height() <= 400 && sh.Height() >= 240);
    CHECK(sh.top >= 0 && sh.bottom <= 400);
  }
  {
    Rect work{0, 0, 1920, 1040};
    Rect t = ToastFrame(500, 500, work, 1.0);
    CHECK(t.Width() == 360 && t.Height() == 96);
    CHECK(t.left == 512 && t.top == 512);  // just below and right of the pointer
    for (auto p : {std::pair<int, int>{1919, 1039}, {1, 1}, {1919, 1}, {1, 1039}}) {
      Rect e = ToastFrame(p.first, p.second, work, 1.0);
      CHECK(e.left >= work.left && e.top >= work.top && e.right <= work.right &&
            e.bottom <= work.bottom);
    }
  }
  {
    Rect a{0, 0, 1000, 800}, b{1000, 0, 2000, 800};
    std::vector<Rect> screens{a, b};
    CHECK(PickAreaContaining(1500, 100, screens) == 1);
    CHECK(PickAreaContaining(10, 10, screens) == 0);
    CHECK(PickAreaContaining(5000, 5000, screens) == 0);
    CHECK(PickAreaContaining(0, 0, {}) == -1);
  }

  // ---- Esc (E1) ----
  {
    ClosePlan a = PlanClose(true, true);
    CHECK(a.show_manage && !a.activate_kusunga && a.reactivate_target);
    ClosePlan b = PlanClose(false, true);
    CHECK(!b.show_manage && !b.activate_kusunga && b.reactivate_target);
    ClosePlan c = PlanClose(true, false);  // Kusunga itself was in front
    CHECK(c.show_manage && c.activate_kusunga && !c.reactivate_target);
    ClosePlan d = PlanClose(false, false);
    CHECK(!d.show_manage && !d.activate_kusunga && !d.reactivate_target);
  }

  // ---- putting the history window back (W1) ----
  // was_visible, was_minimised, show_manage, activate
  CHECK(DecideRestoreShow(true, false, false, false) == RestoreShow::kHide);
  CHECK(DecideRestoreShow(false, false, false, false) == RestoreShow::kHide);
  CHECK(DecideRestoreShow(true, false, true, false) == RestoreShow::kShowNoActivate);
  CHECK(DecideRestoreShow(true, false, true, true) == RestoreShow::kShowActivate);
  // A minimised history window stays minimised, keeping its taskbar button,
  // and never takes the focus.
  CHECK(DecideRestoreShow(true, true, false, false) == RestoreShow::kMinimizedNoActivate);
  CHECK(DecideRestoreShow(true, true, true, true) == RestoreShow::kMinimizedNoActivate);
  // A window that was hidden is never shown by the restore, whatever is asked
  // (the picker comes from the tray with the history window closed).
  CHECK(DecideRestoreShow(false, false, true, true) == RestoreShow::kHide);
  // The toast path never activates.
  CHECK(ShowCommandToOpenSmallWindow(true) == ShowCommand::kShowNoActivate);
  CHECK(ShowCommandToOpenSmallWindow(false) == ShowCommand::kRestore);

  // ---- W3: no WS_MINIMIZE or WS_MAXIMIZE in the restored style ----
  {
    const uintptr_t kOverlapped = 0x00CF0000;  // WS_OVERLAPPEDWINDOW
    const uintptr_t kVisible = 0x10000000;
    CHECK(StyleForRestore(kOverlapped | kVisible | 0x20000000) ==
          (kOverlapped | kVisible));
    CHECK(StyleForRestore(kOverlapped | kVisible | 0x01000000) ==
          (kOverlapped | kVisible));
    CHECK(StyleForRestore(kOverlapped | kVisible | 0x21000000) ==
          (kOverlapped | kVisible));
    CHECK(StyleForRestore(kOverlapped) == kOverlapped);
    // Bits above 32 (LONG_PTR on 64-bit) are kept.
    CHECK(StyleForRestore((uintptr_t(1) << 40) | 0x20000000) == (uintptr_t(1) << 40));
    // A maximised window is re-maximised only when the restore activates.
    CHECK(DecideRestoreShow(true, false, true, true, true) == RestoreShow::kShowMaximizedActivate);
    CHECK(DecideRestoreShow(true, false, true, false, true) == RestoreShow::kShowNoActivate);
    CHECK(DecideRestoreShow(true, true, true, true, true) == RestoreShow::kMinimizedNoActivate);
    CHECK(DecideRestoreShow(true, false, false, false, true) == RestoreShow::kHide);
  }

  // ---- W4: screen coordinates of the rectangle to restore ----
  {
    // Normal state: the real window rectangle (already in screen coordinates).
    Rect r = RectToRestore(true, Rect{100, 50, 900, 650}, Rect{90, 40, 890, 640}, 0, 40);
    CHECK(r.left == 100 && r.top == 50 && r.right == 900 && r.bottom == 650);
    // Minimised or maximised: the normal position is in workspace coordinates
    // (relative to the primary work area), so the work-area origin is added.
    Rect n = RectToRestore(false, Rect{-32000, -32000, -31840, -31972},
                           Rect{100, 50, 900, 650}, 0, 40);
    CHECK(n.left == 100 && n.top == 90 && n.right == 900 && n.bottom == 690);
    Rect m = RectToRestore(false, Rect{0, 0, 1, 1}, Rect{10, 10, 110, 110}, 70, 0);
    CHECK(m.left == 80 && m.top == 10 && m.right == 180 && m.bottom == 110);
    CHECK(n.Width() == 800 && n.Height() == 600);
  }

  // ---- W5: putting the history window back never leaves it on screen ----
  {
    // The style written back keeps the window's own WS_VISIBLE, whatever was
    // saved; WS_MINIMIZE and WS_MAXIMIZE still go (W3), higher bits stay.
    CHECK(RestoredStyle(kStyleOverlapped, kStylePopup | kStyleVisible) ==
          (kStyleOverlapped | kStyleVisible));
    CHECK(RestoredStyle(kStyleOverlapped | kStyleVisible, kStylePopup) ==
          kStyleOverlapped);
    CHECK(RestoredStyle(kStyleOverlapped | kStyleVisible | kStyleMinimize,
                        kStyleVisible) == (kStyleOverlapped | kStyleVisible));
    CHECK(RestoredStyle((uintptr_t(1) << 40) | kStyleMaximize, 0) ==
          (uintptr_t(1) << 40));

    // The picker or the toast, on screen.
    const uintptr_t kSmallShape = kStylePopup | kStyleVisible;

    // The PM's Windows step: the history window was closed to the tray, then
    // a pick pasted into Notepad. The picker leaves the screen for real, the
    // history frame and size are never seen, and the window is the hidden
    // history window again for the next picker or "Open Kusunga".
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped,
                 DecideRestoreShow(false, false, false, false));
      CHECK(!w.on_screen);
      CHECK(w.Agrees());
      CHECK(!w.moved_on_screen);
      CHECK(w.style == kStyleOverlapped);
    }
    // The same restore runs for Esc and a click outside, and when the toast
    // goes: a history window that was hidden stays hidden, whatever is asked.
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped, DecideRestoreShow(false, false, true, true));
      CHECK(!w.on_screen && w.Agrees() && !w.moved_on_screen);
    }
    // A pick with the history window on screen hides it as well (the paste
    // goes to the other app). Its saved WS_VISIBLE is not written onto the
    // hidden window, and its frame is not seen on the way.
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped | kStyleVisible,
                 DecideRestoreShow(true, false, false, false));
      CHECK(!w.on_screen);
      CHECK(w.Agrees());
      CHECK(!w.moved_on_screen);
      CHECK(w.style == kStyleOverlapped);
    }
    // A window that ends hidden is hidden first, then gets its style and place.
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped, RestoreShow::kHide);
      CHECK(w.log == (std::vector<std::string>{"hide", "style", "move"}));
    }
    // Esc with the history window on screen: it comes back where it was, on
    // screen, in the same order as before W5 (style, place, show).
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped | kStyleVisible,
                 DecideRestoreShow(true, false, true, false));
      CHECK(w.on_screen && w.Agrees());
      CHECK(w.style == (kStyleOverlapped | kStyleVisible));
      CHECK(w.log == (std::vector<std::string>{"style", "move", "show"}));
    }
    // A minimised history window is minimised again by the show command, and
    // the picker or the toast never turns into the history frame and size on
    // screen on the way (R2): it is hidden first, gets its style and its
    // saved place while hidden, and only then is shown minimised. The style
    // written has no WS_MINIMIZE (W3) and no WS_VISIBLE, as the window is
    // hidden at that moment.
    {
      FakeRestoreWindow w(kSmallShape);
      RunRestore(w, kStyleOverlapped | kStyleVisible | kStyleMinimize,
                 DecideRestoreShow(true, true, false, false));
      CHECK(w.on_screen && w.Agrees());
      CHECK(!w.moved_on_screen);
      CHECK(w.written == kStyleOverlapped);
      CHECK(w.style == (kStyleOverlapped | kStyleVisible));
      CHECK(w.log ==
            (std::vector<std::string>{"hide", "style", "move", "show"}));
    }
  }

  // ---- DPI of the pointer's monitor (W2) ----
  CHECK(ScaleFromDpi(96) == 1.0);
  CHECK(ScaleFromDpi(144) == 1.5);
  CHECK(ScaleFromDpi(192) == 2.0);
  CHECK(ScaleFromDpi(0) == 1.0);  // unknown: no scaling

  // ---- The window's minimum size (WM_GETMINMAXINFO, reviewer F2) ----
  {
    // The history window: 360 x 400 points, in pixels at the window's scale.
    TrackSize normal = MinTrackSize(false, 1.0);
    CHECK(normal.width == 360 && normal.height == 400);
    TrackSize at150 = MinTrackSize(false, ScaleFromDpi(144));
    CHECK(at150.width == 540 && at150.height == 600);
    TrackSize at125 = MinTrackSize(false, ScaleFromDpi(120));
    CHECK(at125.width == 450 && at125.height == 500);
    // The picker and the toast are smaller: no minimum while they show.
    TrackSize small = MinTrackSize(true, 2.0);
    CHECK(small.width == 0 && small.height == 0);
    // Both small shapes fit only because there is no minimum.
    Rect toast = ToastFrame(0, 0, Rect{0, 0, 1920, 1080}, 1.0);
    CHECK(toast.Height() < MinTrackSize(false, 1.0).height);
  }

  // ---- Ctrl+V's keys, and the key-ups owed when only some went in ----
  {
    const std::vector<KeyEvent> keys = PasteKeys(0x1D, 0x2F);
    CHECK(keys.size() == 4);
    CHECK(keys[0].vk == kVkControl && keys[0].scan == 0x1D && !keys[0].up);
    CHECK(keys[1].vk == kVkV && keys[1].scan == 0x2F && !keys[1].up);
    CHECK(keys[2].vk == kVkV && keys[2].scan == 0x2F && keys[2].up);
    CHECK(keys[3].vk == kVkControl && keys[3].scan == 0x1D && keys[3].up);
    // Nothing in, or everything in: nothing owed.
    CHECK(KeysToRelease(keys, 0).empty());
    CHECK(KeysToRelease(keys, 4).empty());
    // Ctrl down only: Ctrl up, with its scan code.
    const std::vector<KeyEvent> one = KeysToRelease(keys, 1);
    CHECK(one.size() == 1);
    CHECK(one.size() == 1 && one[0].vk == kVkControl && one[0].up &&
          one[0].scan == 0x1D);
    // Both down: V up, then Ctrl up (the last pressed first).
    const std::vector<KeyEvent> two = KeysToRelease(keys, 2);
    CHECK(two.size() == 2);
    CHECK(two.size() == 2 && two[0].vk == kVkV && two[0].up &&
          two[0].scan == 0x2F && two[1].vk == kVkControl && two[1].up);
    // V already up: Ctrl up.
    const std::vector<KeyEvent> three = KeysToRelease(keys, 3);
    CHECK(three.size() == 1);
    CHECK(three.size() == 1 && three[0].vk == kVkControl && three[0].up);
    // A count SendInput cannot give is read as none in, or all in.
    CHECK(KeysToRelease(keys, -1).empty());
    CHECK(KeysToRelease(keys, 9).empty());
  }

  // ---- paste flow ----
  {
    FakePlatform p;
    CHECK(RunPaste(p, "hello", 200, true) == PasteResult::kPasted);
    CHECK(p.log.size() >= 4);
    // The window that was in front is activated before the picker hides (W7).
    CHECK(p.log[0] == "write" && p.log[1] == "activate" && p.log[2] == "hide");
    CHECK(p.Sent());
    CHECK(p.written == "hello");
  }
  {  // posts only after the target is in front, and its focus has held
     // still for kFocusSettleMs (W7, third round)
    FakePlatform p;
    p.front_after_ms = 120;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() == 120 + kFocusSettleMs);
  }
  {  // focus never comes back: give up at 500 ms, never send
    FakePlatform p;
    p.front_after_ms = -1;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
    CHECK(p.now >= 500 && p.now <= 520);
    CHECK(p.written == "x");
  }
  {  // just in time, and just too late
    FakePlatform p;
    p.front_after_ms = 490;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    FakePlatform q;
    q.front_after_ms = 530;
    CHECK(RunPaste(q, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!q.Sent());
  }
  {  // no target, or a target that is gone or ours
    FakePlatform none;
    CHECK(RunPaste(none, "x", 0, true) == PasteResult::kTargetGone);
    CHECK(!none.Did("activate") && !none.Sent());
    FakePlatform gone;
    gone.target_usable = false;
    CHECK(RunPaste(gone, "x", 200, true) == PasteResult::kTargetGone);
    CHECK(!gone.Did("activate") && !gone.Sent());
    CHECK(gone.written == "x");
  }
  {  // copy-only mode still brings the app back
    FakePlatform p;
    CHECK(RunPaste(p, "x", 200, false) == PasteResult::kCopyOnly);
    CHECK(p.Did("activate") && !p.Sent());
  }
  {  // copy-only mode answers at once, even if the window never comes to the
     // front: it has no keys to wait for (reviewer L2)
    FakePlatform p;
    p.front_after_ms = -1;
    CHECK(RunPaste(p, "x", 200, false) == PasteResult::kCopyOnly);
    CHECK(p.now == 0 && p.Did("activate") && !p.Sent());
  }
  {  // administrator window: no keys are sent
    FakePlatform p;
    p.target_level = kHighRid;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kTargetElevated);
    CHECK(!p.Sent() && p.Did("activate"));
  }
  {  // cannot tell the integrity level: copy only
    FakePlatform p;
    p.target_level = 0;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!p.Sent());
  }
  {  // the level is decided before the focus wait, so an administrator window
     // (or an unknown level) answers at once, even if the window is never
     // seen in front (reviewer L3)
    FakePlatform admin;
    admin.target_level = kHighRid;
    admin.front_after_ms = -1;
    CHECK(RunPaste(admin, "x", 200, true) == PasteResult::kTargetElevated);
    CHECK(admin.now == 0 && admin.Did("activate") && !admin.Sent());
    FakePlatform unknown;
    unknown.target_level = 0;
    unknown.front_after_ms = -1;
    CHECK(RunPaste(unknown, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(unknown.now == 0 && !unknown.Sent());
  }
  {  // wait for Ctrl+Shift to be released
    FakePlatform p;
    p.modifiers_until_ms = 150;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() >= 150);
  }
  {  // held for ever: wait 300 ms, then copy only (lead decision: no keys
     // are sent while a modifier is still down). The 300 ms start once the
     // focus has held still: seen at 20 ms, still at 120 ms.
    FakePlatform p;
    p.modifiers_until_ms = INT32_MAX;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kCopyOnly);
    CHECK(!p.Sent());
    CHECK(p.now == 20 + kFocusSettleMs + kModifierTimeoutMs);
  }
  {  // released at the last moment: still pasted
    FakePlatform p;
    p.modifiers_until_ms = 20 + kFocusSettleMs + 290;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kPasted);
    CHECK(p.SentAt() == 20 + kFocusSettleMs + 290);
  }
  {  // focus stolen while waiting for Ctrl+Shift: never send
    FakePlatform p;
    p.modifiers_until_ms = 200;
    p.steal_at_ms = 150;  // the focus held still from 20 to 120 ms
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
  }
  {  // another app in front from the start
    FakePlatform p;
    p.front_after_ms = -1;
    p.foreground = 300;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFocusTimeout);
    CHECK(!p.Sent());
  }
  {  // clipboard cannot be written
    FakePlatform p;
    p.write_ok = false;
    CHECK(RunPaste(p, "x", 200, true) == PasteResult::kFailed);
    CHECK(!p.Did("activate") && !p.Sent() && p.Did("hide"));
  }
  {  // a long text is passed whole
    FakePlatform p;
    std::string big(100000, 'a');
    RunPaste(p, big, 200, true);
    CHECK(p.written == big);
  }
  {  // answers use the names Dart expects
    CHECK(std::string(PasteResultName(PasteResult::kPasted)) == "pasted");
    CHECK(std::string(PasteResultName(PasteResult::kFocusTimeout)) == "focusTimeout");
    CHECK(std::string(PasteResultName(PasteResult::kTargetGone)) == "targetGone");
    CHECK(std::string(PasteResultName(PasteResult::kTargetElevated)) == "targetElevated");
    CHECK(std::string(PasteResultName(PasteResult::kCopyOnly)) == "copyOnly");
    CHECK(std::string(PasteResultName(PasteResult::kFailed)) == "failed");
    CHECK(std::string(PasteResultName(PasteResult::kNoPermission)) == "noPermission");
  }

  // ---- W7: a pick pastes into the window that was in front ----
  using D = FakeDesktop;
  {
    // The pretend desktop keeps its rules. Rule 1: hiding the active picker
    // activates the window Windows picks; rule 3: only after a moment.
    D d;
    d.HidePicker();
    CHECK(d.activated_by_hide == D::kOther);
    CHECK(d.Foreground() == 0);
    d.Sleep(d.activation_ms);
    CHECK(d.Foreground() == D::kOther);
    // Rule 2: the picker's process is no longer the foreground process, so
    // its call is refused and Notepad's taskbar button flashes.
    d.Activate(D::kNotepad);
    CHECK(d.flashes == 1);
    d.Sleep(100);
    CHECK(d.Foreground() == D::kOther);
    // The foreground process may set the foreground window, and a picker
    // that is no longer the active window hands nothing on when it hides.
    D e;
    e.Activate(D::kNotepad);
    CHECK(e.flashes == 0 && e.Foreground() == 0);
    e.HidePicker();
    CHECK(e.activated_by_hide == 0);
    e.Sleep(e.activation_ms);
    CHECK(e.Foreground() == D::kNotepad);
    // With no foreground window at all, anyone may set it.
    D f;
    f.next_on_hide = 0;
    f.HidePicker();
    f.Activate(D::kNotepad);
    CHECK(f.flashes == 0);
    f.Sleep(f.activation_ms);
    CHECK(f.Foreground() == D::kNotepad);
    // Rule 3: GetForegroundWindow names Notepad before its focus is back;
    // rule 4: a Ctrl+V sent then is lost.
    D g;
    g.notepad_focus_ms = 8;
    g.Activate(D::kNotepad);
    g.Sleep(g.activation_ms);
    CHECK(g.Foreground() == D::kNotepad && !g.HasKeyboardFocus(D::kNotepad));
    g.SendCtrlV();
    CHECK(g.keys_lost && g.pasted_into == 0);
    g.Sleep(8);
    CHECK(g.HasKeyboardFocus(D::kNotepad));
    g.SendCtrlV();
    CHECK(g.pasted_into == D::kNotepad);
  }
  {
    // The model sees W7. The old order hid the picker first: Windows gave the
    // foreground to a window of its own choosing, and the activation asked
    // for afterwards came from a process that was no longer in front. It is
    // refused, Notepad's taskbar button flashes, the 500 ms wait runs out,
    // and nothing is pasted.
    D d;
    CHECK(OldOrderPaste(d, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(d.pasted_into == 0 && !d.Did("send"));
    CHECK(d.flashes == 1);
    CHECK(d.activated_by_hide == D::kOther);
    CHECK(d.Foreground() == D::kOther);
    // Why only sometimes: the old order still pasted when Windows happened to
    // pick Notepad, or let the late call through.
    D a;
    a.next_on_hide = D::kNotepad;
    CHECK(OldOrderPaste(a, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(a.pasted_into == D::kNotepad);
    D b;
    b.background_refused = false;
    CHECK(OldOrderPaste(b, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(b.pasted_into == D::kNotepad);
  }
  {
    // The PM's answer: after a pick, no "Copied" toast and nothing in
    // Notepad. The old flow answered "pasted": GetForegroundWindow named
    // Notepad (Windows had handed it the activation when the picker hid), so
    // Ctrl+V went out before Notepad had its keyboard focus back.
    D d;
    d.next_on_hide = D::kNotepad;
    d.notepad_focus_ms = 8;
    CHECK(OldOrderPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.keys_lost && d.pasted_into == 0);
    // The fix sends only once Notepad is in front with its focus back.
    D e;
    e.next_on_hide = D::kNotepad;
    e.notepad_focus_ms = 8;
    CHECK(RunPaste(e, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(!e.keys_lost && e.pasted_into == D::kNotepad);
  }
  {
    // Notepad's focus never comes back: the old flow lost the keys and said
    // "pasted"; now the wait runs out and the "Copied" toast shows.
    D old;
    old.notepad_focus_ms = -1;
    old.background_refused = false;
    CHECK(OldOrderPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(old.keys_lost);
    // (Windows would pick Notepad itself here, so only the focus check stops
    // the send.)
    D d;
    d.next_on_hide = D::kNotepad;
    d.notepad_focus_ms = -1;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!d.Did("send") && !d.keys_lost);
    CHECK(d.now >= 500 && d.now <= 510);
    // The focus goes away while Ctrl is still held (after it held still from
    // 20 to 120 ms): the check right before sending sees it, and nothing is
    // sent.
    D late;
    late.next_on_hide = D::kNotepad;
    late.modifiers_until_ms = 200;
    late.notepad_focus_lost_at = 150;
    CHECK(RunPaste(late, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!late.Did("send") && !late.keys_lost);
  }
  {
    // The fix: Notepad is activated while the picker is still the foreground
    // window, then the picker hides. Windows chooses nothing, nothing flashes,
    // and Ctrl+V goes to Notepad. The picker leaves the screen at once, not
    // after the wait.
    D d;
    CHECK(RunPaste(d, "hello", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.pasted_into == D::kNotepad);
    CHECK(d.flashes == 0);
    CHECK(d.activated_by_hide == 0);
    CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide",
                                             "watcher", "send"}));
    CHECK(d.hidden_at == 0);
    CHECK(d.Foreground() == D::kNotepad);
    CHECK(d.written == "hello");
  }
  {
    // Every desktop: whichever window Windows would pick, whether a late call
    // would be refused, however long Notepad takes to activate and to get its
    // focus back, with Enter or with Ctrl still held (Ctrl+number). The new
    // flow always pastes into Notepad and never loses the keys; the old one
    // timed out exactly when Windows picked another window and refused the
    // late call.
    int cases = 0;
    for (uintptr_t next : {D::kOther, D::kNotepad, uintptr_t(0)}) {
      for (bool refused : {true, false}) {
        for (int ms : {0, 1, 10, 15, 60, 250, 450}) {
          for (int focus : {0, 8, 40}) {
            for (int held : {-1, 150, 299}) {
              D d;
              d.next_on_hide = next;
              d.background_refused = refused;
              d.activation_ms = ms;
              d.notepad_focus_ms = focus;
              d.modifiers_until_ms = held;
              CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
              CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
              CHECK(d.flashes == 0 && d.activated_by_hide == 0);
              CHECK(d.hidden_at == 0);
              D old;
              old.next_on_hide = next;
              old.background_refused = refused;
              old.activation_ms = ms;
              old.notepad_focus_ms = focus;
              old.modifiers_until_ms = held;
              const bool old_pasted = OldOrderPaste(old, "x", D::kNotepad,
                                                    true) == PasteResult::kPasted;
              CHECK(old_pasted == !(next == D::kOther && refused));
              cases++;
            }
          }
        }
      }
    }
    CHECK(cases == 3 * 2 * 7 * 3 * 3);
  }
  {
    // Ten picks in a row, with Windows' own choice changing between them as
    // the Z order does: the old order pasted only now and then, the new one
    // every time.
    D old;
    int old_pasted = 0;
    for (int i = 0; i < 10; i++) {
      old.Reopen();
      old.next_on_hide = i % 2 == 0 ? D::kOther : D::kNotepad;
      if (OldOrderPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted) {
        old_pasted++;
      }
    }
    CHECK(old_pasted == 5);
    D d;
    for (int i = 0; i < 10; i++) {
      d.Reopen();
      d.next_on_hide = i % 2 == 0 ? D::kOther : D::kNotepad;
      CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
      CHECK(d.pasted_into == D::kNotepad);
      CHECK(d.hidden_at >= 0 && d.activated_by_hide == 0);
    }
    CHECK(d.flashes == 0);
  }
  {
    // Notepad cannot take the focus (a hung app): the wait runs out, no key
    // is sent, the text stays on the clipboard and the picker is gone. Dart
    // shows the "Copied" toast for focusTimeout: never a silent no-op.
    D d;
    d.notepad_activates = false;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!d.Did("send") && d.pasted_into == 0);
    CHECK(d.written == "x");
    CHECK(d.hidden_at == 0);
    CHECK(d.now >= 500 && d.now <= 510);
    CHECK(d.activated_by_hide == 0);
  }
  {
    // Windows refuses even the foreground process (its documentation allows
    // that): the picker still hides, and a paste happens only if Windows
    // itself then puts Notepad in front, never into another window.
    for (uintptr_t next : {D::kOther, D::kNotepad, uintptr_t(0)}) {
      D d;
      d.refuse_all = true;
      d.next_on_hide = next;
      const PasteResult r = RunPaste(d, "x", D::kNotepad, true);
      if (next == D::kNotepad) {
        CHECK(r == PasteResult::kPasted && d.pasted_into == D::kNotepad);
      } else {
        CHECK(r == PasteResult::kFocusTimeout);
        CHECK(!d.Did("send") && d.pasted_into == 0);
      }
      CHECK(d.hidden_at == 0);
    }
  }
  {
    // Copy-only mode brings Notepad back the same way and sends nothing. It
    // answers at once: with no keys to send there is no focus to wait for
    // (reviewer L2), and Notepad comes to the front as its activation
    // completes.
    D d;
    CHECK(RunPaste(d, "x", D::kNotepad, false) == PasteResult::kCopyOnly);
    CHECK(!d.Did("send"));
    CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide"}));
    CHECK(d.now == 0);
    CHECK(d.flashes == 0 && d.activated_by_hide == 0);
    d.Sleep(d.activation_ms);
    CHECK(d.Foreground() == D::kNotepad);
    // Even when the focus would never be seen (a hung app, a focus that never
    // comes back), copy only answers copyOnly, which Dart logs as
    // pasteCopyOnly, not focusTimeout; the toast is the same "Copied".
    D hung;
    hung.notepad_activates = false;
    CHECK(RunPaste(hung, "x", D::kNotepad, false) == PasteResult::kCopyOnly);
    CHECK(hung.now == 0 && !hung.Did("send"));
    D unfocused;
    unfocused.notepad_focus_ms = -1;
    CHECK(RunPaste(unfocused, "x", D::kNotepad, false) ==
          PasteResult::kCopyOnly);
    CHECK(unfocused.now == 0 && !unfocused.Did("send"));
  }
  {
    // Reviewer L3: an administrator window gets no keys whatever its focus,
    // so its level is read before the focus wait. With the focus never seen
    // (a hung app, a focus that never comes back) it still gets its own
    // answer, which Dart shows as the administrator toast, and at once; it
    // was focusTimeout after 500 ms, the plain "Copied" toast.
    for (bool activates : {true, false}) {
      D d;
      d.notepad_level = kHighRid;
      d.notepad_activates = activates;
      d.notepad_focus_ms = -1;
      CHECK(RunPaste(d, "x", D::kNotepad, true) ==
            PasteResult::kTargetElevated);
      CHECK(d.now == 0 && !d.Did("send"));
      CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide"}));
    }
    // With its focus back in time: the same answer, without the wait either,
    // and Notepad still comes to the front, as for a copy.
    D d;
    d.notepad_level = kHighRid;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kTargetElevated);
    CHECK(d.now == 0 && !d.Did("send"));
    d.Sleep(d.activation_ms);
    CHECK(d.Foreground() == D::kNotepad);
    // A level that cannot be read: copy only, at once.
    D unknown;
    unknown.notepad_level = 0;
    unknown.notepad_focus_ms = -1;
    CHECK(RunPaste(unknown, "x", D::kNotepad, true) == PasteResult::kCopyOnly);
    CHECK(unknown.now == 0 && !unknown.Did("send"));
    // The order is kept otherwise: copy-only mode answers before the level
    // is read.
    D copy;
    copy.notepad_level = kHighRid;
    CHECK(RunPaste(copy, "x", D::kNotepad, false) == PasteResult::kCopyOnly);
  }
  {
    // Nothing to hand the focus to (no window, or Kusunga's own): the picker
    // hides and Windows picks the next window, as before W7.
    D none;
    CHECK(RunPaste(none, "x", 0, true) == PasteResult::kTargetGone);
    CHECK(!none.Did("activate") && !none.Did("send"));
    CHECK(none.hidden_at == 0 && none.activated_by_hide == D::kOther);
    D ours;
    CHECK(RunPaste(ours, "x", D::kPicker, true) == PasteResult::kTargetGone);
    CHECK(!ours.Did("activate") && !ours.Did("send") && ours.hidden_at == 0);
    // The text cannot be written: the picker hides, nothing is activated.
    D failed;
    failed.write_ok = false;
    CHECK(RunPaste(failed, "x", D::kNotepad, true) == PasteResult::kFailed);
    CHECK(!failed.Did("activate") && !failed.Did("send"));
    CHECK(failed.hidden_at == 0);
  }

  // ---- Reviewer M1: the focus check reads the foreground thread ----
  {
    // The pretend desktop keeps rule 6. A console window: conhost's thread
    // gets its keys, while GetWindowThreadProcessId names the client's
    // thread, which has no input queue.
    D d;
    d.notepad_kind = D::Kind::kConsole;
    d.Activate(D::kNotepad);
    d.HidePicker();
    d.Sleep(d.activation_ms);
    uintptr_t active = 0;
    uintptr_t focus = 0;
    CHECK(d.WindowThread(D::kNotepad) == D::kClientThread);
    CHECK(!d.GuiThreadInfo(D::kClientThread, &active, &focus));
    CHECK(d.GuiThreadInfo(0, &active, &focus));
    CHECK(active == D::kNotepad && focus == D::kNotepad);
    CHECK(d.GuiThreadInfo(D::kNotepadThread, &active, &focus));
    CHECK(active == D::kNotepad && focus == D::kNotepad);
    // A queue that is not the foreground one has no active window.
    CHECK(d.GuiThreadInfo(D::kPickerThread, &active, &focus));
    CHECK(active == 0 && focus == 0);
    // No foreground window at all: the foreground thread cannot be read.
    D none;
    none.next_on_hide = 0;
    none.HidePicker();
    CHECK(!none.GuiThreadInfo(0, &active, &focus));
    // A UWP frame: ApplicationFrameHost's thread is named, and shares the
    // app's queue, where the focus is on the CoreWindow.
    D uwp;
    uwp.notepad_kind = D::Kind::kUwpFrame;
    uwp.Activate(D::kNotepad);
    uwp.Sleep(uwp.activation_ms);
    CHECK(uwp.WindowThread(D::kNotepad) == D::kFrameHostThread);
    CHECK(uwp.GuiThreadInfo(0, &active, &focus));
    CHECK(active == D::kNotepad && focus == D::kNotepadInner);
  }
  {
    // A paste into cmd or PowerShell in the Windows Console Host. The check
    // the bridge had from 9f52d58 (W7) asked GetGUIThreadInfo about the
    // thread GetWindowThreadProcessId names: the console's client, which has
    // no input queue, so the focus was never seen and every paste into a
    // classic console became the "Copied" toast, though it pasted before W7.
    // The foreground thread is conhost's, with the console window active and
    // focused: the paste goes out.
    D old;
    old.notepad_kind = D::Kind::kConsole;
    old.focus_lookup = D::FocusLookup::kOwnerThread;
    CHECK(RunPaste(old, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!old.Did("send") && old.Foreground() == D::kNotepad);
    CHECK(old.now >= 500 && old.now <= 510);
    D d;
    d.notepad_kind = D::Kind::kConsole;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
    CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide",
                                             "watcher", "send"}));
  }
  {
    // Every kind of window on the desktops of the W7 sweep: the foreground
    // thread's check pastes into each one and never loses the keys; the
    // owner thread's failed only the console. Neither needs the focus on the
    // active window itself (a XAML island's input site, a UWP app's
    // CoreWindow).
    int cases = 0;
    for (D::Kind kind : {D::Kind::kPlain, D::Kind::kXamlIsland,
                         D::Kind::kUwpFrame, D::Kind::kConsole}) {
      for (uintptr_t next : {D::kOther, D::kNotepad, uintptr_t(0)}) {
        for (int ms : {0, 15, 250}) {
          for (int focus : {0, 8, 40}) {
            D d;
            d.notepad_kind = kind;
            d.next_on_hide = next;
            d.activation_ms = ms;
            d.notepad_focus_ms = focus;
            CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
            CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
            D old;
            old.notepad_kind = kind;
            old.next_on_hide = next;
            old.activation_ms = ms;
            old.notepad_focus_ms = focus;
            old.focus_lookup = D::FocusLookup::kOwnerThread;
            CHECK(RunPaste(old, "x", D::kNotepad, true) ==
                  (kind == D::Kind::kConsole ? PasteResult::kFocusTimeout
                                             : PasteResult::kPasted));
            CHECK(!old.keys_lost);
            cases++;
          }
        }
      }
    }
    CHECK(cases == 4 * 3 * 3 * 3);
  }

  // ---- W7, third round: Ctrl+V waits for the focus to hold still ----
  {
    // The pretend desktop keeps rule 7. A XAML island (Windows 11 Notepad):
    // the focus comes back to the frame first and moves inside 30 ms later.
    // GetGUIThreadInfo shows a focus window all along; keys that reach the
    // frame are lost.
    D d;
    d.notepad_kind = D::Kind::kXamlIsland;
    d.frame_focus_ms = 30;
    d.Activate(D::kNotepad);
    d.HidePicker();
    d.Sleep(d.activation_ms);
    uintptr_t active = 0;
    uintptr_t focus = 0;
    CHECK(d.ForegroundFocus(&active, &focus));
    CHECK(active == D::kNotepad && focus == D::kNotepad);
    d.SendCtrlV();
    CHECK(d.keys_lost && d.keys_on_frame && d.pasted_into == 0);
    d.Sleep(30);
    CHECK(d.ForegroundFocus(&active, &focus));
    CHECK(active == D::kNotepad && focus == D::kNotepadInner);
    d.SendCtrlV();
    CHECK(d.pasted_into == D::kNotepad);
    // The app reads the keys a moment after they are sent, and they go to
    // the focus it has then: here, none (a gap from 25 to 35 ms).
    D e;
    e.focus_gaps = {{25, 35}};
    e.key_read_ms = 7;
    e.Activate(D::kNotepad);
    e.HidePicker();
    e.Sleep(20);
    CHECK(e.HasKeyboardFocus(D::kNotepad));
    e.SendCtrlV();
    CHECK(!e.keys_lost && e.pasted_into == 0);  // not read yet
    e.Finish();
    CHECK(e.keys_lost && e.pasted_into == 0);
  }
  {
    // The model sees W7 a third time. The PM's Windows 11 Notepad got
    // nothing, there was no "Copied" toast, and Ctrl+V by hand worked: the
    // flow up to 6f3ddae sent at the first look that showed a focus window,
    // and the window it showed was the frame.
    D old;
    old.notepad_kind = D::Kind::kXamlIsland;
    old.frame_focus_ms = 30;
    CHECK(OneLookPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(old.keys_lost && old.keys_on_frame && old.pasted_into == 0);
    // The fix sends once the same focus window has held for 100 ms: seen on
    // the frame at 20 ms, inside at 50 ms (it moved at 45), still at 150 ms.
    D d;
    d.notepad_kind = D::Kind::kXamlIsland;
    d.frame_focus_ms = 30;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
    CHECK(d.now == 50 + kFocusSettleMs);
    // Ctrl+V by hand, a moment later, works in both.
    old.Sleep(200);
    old.SendCtrlV();
    CHECK(old.pasted_into == D::kNotepad);
  }
  {
    // A focus that goes and comes back a few times before it stays. The old
    // flow sent at the first look; the app read the keys 9 ms later, in a
    // gap, and they were lost with no toast. The fix waits for 100 ms with
    // no change: the last gap ends at 92 ms, so the keys go at 200 ms.
    const std::vector<std::pair<int, int>> gaps = {
        {28, 32}, {58, 62}, {88, 92}};
    D old;
    old.focus_gaps = gaps;
    old.key_read_ms = 9;
    CHECK(OneLookPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
    old.Finish();
    CHECK(old.keys_lost && old.pasted_into == 0);
    D d;
    d.focus_gaps = gaps;
    d.key_read_ms = 9;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.now == 100 + kFocusSettleMs);
    d.Finish();
    CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
  }
  {
    // The wait is bounded. A focus that never holds still for 100 ms: no
    // keys, the "Copied" toast, and the wait ends at 600 ms (500 to see the
    // focus, 100 for it to hold).
    D restless;
    for (int t = 50; t < 5000; t += 50) {
      restless.focus_gaps.push_back({t - 2, t + 3});
    }
    CHECK(RunPaste(restless, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    CHECK(!restless.Did("send") && !restless.keys_lost);
    CHECK(restless.now == kFocusTimeoutMs + kFocusSettleMs);
    // Seen, then gone for good: the same.
    D gone;
    gone.notepad_focus_lost_at = 60;
    CHECK(RunPaste(gone, "x", D::kNotepad, true) == PasteResult::kFocusTimeout);
    CHECK(!gone.Did("send") && gone.now == kFocusTimeoutMs + kFocusSettleMs);
    // Seen just in time (at 500 ms) and still: pasted at 600 ms.
    D late;
    late.activation_ms = 495;
    CHECK(RunPaste(late, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(late.pasted_into == D::kNotepad && late.now == 600);
    // Not seen by 500 ms: the wait ends then, as before.
    D never;
    never.activation_ms = 505;
    CHECK(RunPaste(never, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    CHECK(!never.Did("send") && never.now == kFocusTimeoutMs);
    // The focus moves after it held still, while Ctrl is still down: the
    // check right before sending sees another window, and nothing is sent.
    D moved;
    moved.notepad_kind = D::Kind::kXamlIsland;
    moved.frame_focus_ms = 150;  // inside at 165 ms, after the hold
    moved.modifiers_until_ms = 200;
    CHECK(RunPaste(moved, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    CHECK(!moved.Did("send") && !moved.keys_lost);
  }
  {
    // Every kind of window, however long its focus stays on the frame: the
    // fix pastes into the window that ends up with the focus and never sends
    // to a frame. The flow up to 6f3ddae lost the keys whenever the focus of
    // a XAML island or a UWP app came back to the frame first.
    int cases = 0;
    for (D::Kind kind : {D::Kind::kPlain, D::Kind::kXamlIsland,
                         D::Kind::kUwpFrame, D::Kind::kConsole}) {
      const bool inner =
          kind == D::Kind::kXamlIsland || kind == D::Kind::kUwpFrame;
      for (int frame : {0, 10, 30, 90}) {
        for (int ms : {0, 15, 250}) {
          for (int focus : {0, 8, 40}) {
            D d;
            d.notepad_kind = kind;
            d.frame_focus_ms = frame;
            d.activation_ms = ms;
            d.notepad_focus_ms = focus;
            CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
            CHECK(d.pasted_into == D::kNotepad && !d.keys_lost);
            CHECK(d.now <= kFocusTimeoutMs + kFocusSettleMs);
            D old;
            old.notepad_kind = kind;
            old.frame_focus_ms = frame;
            old.activation_ms = ms;
            old.notepad_focus_ms = focus;
            CHECK(OneLookPaste(old, "x", D::kNotepad, true) ==
                  PasteResult::kPasted);
            CHECK(old.keys_lost == (inner && frame >= 10));
            cases++;
          }
        }
      }
    }
    CHECK(cases == 4 * 4 * 3 * 3);
  }

  // ---- W7, third round: Windows takes fewer keys than were sent ----
  {
    // The pretend desktop keeps rule 8. SendInput took Ctrl only: no Ctrl+V,
    // and Ctrl stays down for the whole system.
    D d;
    d.insert_limits = {1};
    d.Activate(D::kNotepad);
    d.HidePicker();
    d.Sleep(d.activation_ms);
    CHECK(d.SendCtrlV() == 1);
    d.Finish();
    CHECK(d.pasted_into == 0 && !d.keys_lost && d.KeysDown() == 1);
    // Both key-downs went in: the app has its Ctrl+V, and V and Ctrl stay
    // down.
    D e;
    e.insert_limits = {2};
    e.Activate(D::kNotepad);
    e.HidePicker();
    e.Sleep(e.activation_ms);
    CHECK(e.SendCtrlV() == 2);
    CHECK(e.pasted_into == D::kNotepad && e.KeysDown() == 2);
    // An app that reads scan codes ignores keys without one; the same keys
    // with their scan codes paste.
    D f;
    f.needs_scan_codes = true;
    f.Activate(D::kNotepad);
    f.HidePicker();
    f.Sleep(f.activation_ms);
    SendCtrlVUnchecked(f);
    CHECK(f.pasted_into == 0 && f.keys_ignored && f.KeysDown() == 0);
    f.SendCtrlV();
    CHECK(f.pasted_into == D::kNotepad);
  }
  {
    // The flow up to 6f3ddae did not look at SendInput's answer. When no
    // Ctrl+V went in it said "pasted", with no toast; with Ctrl alone in,
    // Ctrl stayed down too. Now it is copy only, the "Copied" toast shows,
    // and a key that went down is released.
    for (int limit : {0, 1}) {
      D old;
      old.insert_limits = {limit};
      CHECK(OneLookPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
      old.Finish();
      CHECK(old.pasted_into == 0 && old.KeysDown() == limit);
      D d;
      d.insert_limits = {limit};
      CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kCopyOnly);
      d.Finish();
      CHECK(d.pasted_into == 0 && d.KeysDown() == 0);
      CHECK(d.Did("release") == (limit == 1));
    }
    // Both key-downs in (and V's key-up, or not): the paste happened; the
    // keys still down are released.
    for (int limit : {2, 3}) {
      D d;
      d.insert_limits = {limit};
      CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
      CHECK(d.pasted_into == D::kNotepad && d.KeysDown() == 0);
      CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide",
                                               "watcher", "send", "release"}));
    }
    // Everything in: one call, nothing to release.
    D all;
    CHECK(RunPaste(all, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(all.KeysDown() == 0 && !all.Did("release"));
    // The release refused as well: nothing more the flow can do; the next
    // real press of Ctrl releases it.
    D stuck;
    stuck.insert_limits = {1, 0};
    CHECK(RunPaste(stuck, "x", D::kNotepad, true) == PasteResult::kCopyOnly);
    CHECK(stuck.Did("release") && stuck.KeysDown() == 1);
    // An app that reads scan codes: the old flow's keys had none (wScan 0),
    // and it said "pasted"; the fix sends them.
    D old_scan;
    old_scan.needs_scan_codes = true;
    CHECK(OneLookPaste(old_scan, "x", D::kNotepad, true) ==
          PasteResult::kPasted);
    CHECK(old_scan.pasted_into == 0 && old_scan.keys_ignored);
    D scan;
    scan.needs_scan_codes = true;
    CHECK(RunPaste(scan, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(scan.pasted_into == D::kNotepad && !scan.keys_ignored);
  }

  // ---- W7, third round: the clipboard is free when Ctrl+V goes out ----
  {
    // The pretend desktop keeps rule 9. Kusunga's watcher reads a history
    // pick once the flow returns; an app that reads its Ctrl+V while the
    // watcher has the clipboard open pastes nothing.
    D d;
    d.key_read_ms = 2;
    d.WriteClipboard("x");
    d.Activate(D::kNotepad);
    d.HidePicker();
    d.Sleep(d.activation_ms);
    uint32_t error = 0;
    CHECK(d.ClipboardFree(&error));
    d.SendCtrlV();
    d.Finish();
    CHECK(d.clipboard_busy && d.pasted_into == 0);
    // Read before the keys go out, it holds nothing afterwards.
    D e;
    e.key_read_ms = 2;
    e.WriteClipboard("x");
    e.Activate(D::kNotepad);
    e.HidePicker();
    e.Sleep(e.activation_ms);
    CHECK(e.ReadClipboardChange());
    CHECK(!e.ReadClipboardChange());  // read once
    e.SendCtrlV();
    e.Finish();
    CHECK(!e.clipboard_busy && e.pasted_into == D::kNotepad);
    // Another app holding it: OpenClipboard fails, ERROR_ACCESS_DENIED.
    D f;
    f.other_holds_from = 0;
    f.other_holds_until = 50;
    error = 0;
    CHECK(!f.ClipboardFree(&error) && error == 5);
    f.Sleep(50);
    CHECK(f.ClipboardFree(&error));
  }
  {
    // The model sees the race. The flow up to 6f3ddae sent Ctrl+V and
    // returned; the watcher then read the pick while the app was opening the
    // clipboard to paste it. The app pasted nothing, the flow had said
    // "pasted", and no toast showed. Ctrl+V by hand works: the watcher is
    // long done by then.
    D old;
    old.key_read_ms = 2;
    CHECK(OneLookPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
    old.Finish();
    CHECK(old.clipboard_busy && old.pasted_into == 0);
    old.SendCtrlV();
    old.Finish();
    CHECK(old.pasted_into == D::kNotepad);
    // A snippet's change is skipped unread: the same flow pasted it.
    D snippet;
    snippet.snippet = true;
    snippet.key_read_ms = 2;
    CHECK(OneLookPaste(snippet, "x", D::kNotepad, true) ==
          PasteResult::kPasted);
    snippet.Finish();
    CHECK(!snippet.clipboard_busy && snippet.pasted_into == D::kNotepad);
    // The fix has the watcher read the pick before the keys go out.
    for (bool is_snippet : {false, true}) {
      for (int read_ms : {0, 1, 2, 3, 9}) {
        D d;
        d.snippet = is_snippet;
        d.key_read_ms = read_ms;
        CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
        d.Finish();
        CHECK(!d.clipboard_busy && d.pasted_into == D::kNotepad);
        CHECK(d.log == (std::vector<std::string>{"write", "activate", "hide",
                                                 "watcher", "send"}));
      }
    }
  }
  {
    // Another app has the clipboard open (Windows' clipboard history,
    // another clipboard manager): the flow waits for it, up to 200 ms after
    // the focus held still (here at 120 ms), then sends.
    D d;
    d.other_holds_from = 0;
    d.other_holds_until = 300;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.pasted_into == D::kNotepad && !d.clipboard_busy);
    CHECK(d.now == 300);
    // The flow up to 6f3ddae sent at 20 ms, into a clipboard the app could
    // not open.
    D old;
    old.other_holds_from = 0;
    old.other_holds_until = 300;
    CHECK(OneLookPaste(old, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(old.clipboard_busy && old.pasted_into == 0);
    // Held longer: no keys after 200 ms; copy only, the "Copied" toast.
    D held;
    held.other_holds_from = 0;
    held.other_holds_until = INT32_MAX;
    CHECK(RunPaste(held, "x", D::kNotepad, true) == PasteResult::kCopyOnly);
    CHECK(!held.Did("send") && held.pasted_into == 0);
    CHECK(held.now == 20 + kFocusSettleMs + kClipboardTimeoutMs);
    // The focus goes while the flow waits for the clipboard: the check
    // before sending sees it, and nothing is sent.
    D moved;
    moved.other_holds_from = 0;
    moved.other_holds_until = 200;
    moved.notepad_focus_lost_at = 150;
    CHECK(RunPaste(moved, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    CHECK(!moved.Did("send") && !moved.keys_lost);
  }
  {
    // Nothing for the watcher to read (not listening): nothing logged, and
    // no wait.
    D d;
    d.watcher = false;
    CHECK(RunPaste(d, "x", D::kNotepad, true) == PasteResult::kPasted);
    CHECK(d.log ==
          (std::vector<std::string>{"write", "activate", "hide", "send"}));
    CHECK(d.now == 20 + kFocusSettleMs);
    // Copy only, an administrator window, a focus that never comes: the flow
    // returns before the clipboard step, and the watcher reads the pick
    // afterwards, as before.
    D copy;
    CHECK(RunPaste(copy, "x", D::kNotepad, false) == PasteResult::kCopyOnly);
    D admin;
    admin.notepad_level = kHighRid;
    CHECK(RunPaste(admin, "x", D::kNotepad, true) ==
          PasteResult::kTargetElevated);
    D hung;
    hung.notepad_activates = false;
    CHECK(RunPaste(hung, "x", D::kNotepad, true) ==
          PasteResult::kFocusTimeout);
    for (const D* r : {&copy, &admin, &hung}) CHECK(!r->Did("watcher"));
  }

  // ---- Reviewer R2: Alt or Shift pressed after the modifier wait ----
  {
    // Rule 10 itself: Ctrl+V with Shift down does not paste.
    D rule;
    rule.modifier_pressed_from = 0;
    rule.modifier_pressed_until = 1000;
    rule.Activate(D::kNotepad);
    rule.Sleep(50);
    CHECK(rule.SendCtrlV() == 4);
    rule.Finish();
    CHECK(rule.pasted_into == 0 && rule.keys_with_modifier);
    // Shift pressed while the flow waits for the clipboard (free at 200 ms),
    // after the modifier wait found the keys up at 120 ms. The flow sent
    // Ctrl+V at 200 ms and said "pasted", with no toast; the last look now
    // checks the keys again: copy only, the "Copied" toast, and
    // pasteTraceFocusState 7.
    D shift;
    shift.other_holds_from = 0;
    shift.other_holds_until = 200;
    shift.modifier_pressed_from = 150;
    shift.modifier_pressed_until = 400;
    std::vector<TraceEntry> trace;
    CHECK(RunPaste(shift, "x", D::kNotepad, true, &trace) ==
          PasteResult::kCopyOnly);
    shift.Finish();
    CHECK(!shift.Did("send") && shift.KeysDown() == 0);
    CHECK(shift.pasted_into == 0 && !shift.keys_with_modifier);
    CHECK(SameTrace(
        trace, {"pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
                "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
                "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
                "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 0",
                "pasteTraceWatcher 0", "pasteTraceClipboard 80",
                "pasteTraceClipboardError 5", "pasteTraceFocusState 7",
                "pasteTraceResult 5", "pasteTraceEnd 200"}));
    // Let go before the last look: pasted, as before.
    D early;
    early.other_holds_from = 0;
    early.other_holds_until = 200;
    early.modifier_pressed_from = 150;
    early.modifier_pressed_until = 190;
    CHECK(RunPaste(early, "x", D::kNotepad, true) == PasteResult::kPasted);
    early.Finish();
    CHECK(early.pasted_into == D::kNotepad && !early.keys_with_modifier);
  }

  // ---- W7, third round: the paste trace ----
  {
    // The step names are Dart's log codes (lib/log/app_log.dart).
    const std::vector<std::pair<TraceStep, std::string>> names = {
        {TraceStep::kWrite, "pasteTraceWrite"},
        {TraceStep::kActivate, "pasteTraceActivate"},
        {TraceStep::kHide, "pasteTraceHide"},
        {TraceStep::kLevel, "pasteTraceLevel"},
        {TraceStep::kFront, "pasteTraceFront"},
        {TraceStep::kFocus, "pasteTraceFocus"},
        {TraceStep::kFocusMoves, "pasteTraceFocusMoves"},
        {TraceStep::kSteady, "pasteTraceSteady"},
        {TraceStep::kFocusOnFrame, "pasteTraceFocusOnFrame"},
        {TraceStep::kFocusState, "pasteTraceFocusState"},
        {TraceStep::kModifiers, "pasteTraceModifiers"},
        {TraceStep::kWatcher, "pasteTraceWatcher"},
        {TraceStep::kClipboard, "pasteTraceClipboard"},
        {TraceStep::kClipboardError, "pasteTraceClipboardError"},
        {TraceStep::kSent, "pasteTraceSent"},
        {TraceStep::kSendError, "pasteTraceSendError"},
        {TraceStep::kResult, "pasteTraceResult"},
        {TraceStep::kEnd, "pasteTraceEnd"},
    };
    for (const auto& [step, name] : names) {
      CHECK(std::string(TraceStepName(step)) == name);
    }
    // The numbers the result and the focus state are logged as.
    CHECK(static_cast<int>(PasteResult::kPasted) == 0);
    CHECK(static_cast<int>(PasteResult::kFocusTimeout) == 2);
    CHECK(static_cast<int>(PasteResult::kTargetGone) == 3);
    CHECK(static_cast<int>(PasteResult::kTargetElevated) == 4);
    CHECK(static_cast<int>(PasteResult::kCopyOnly) == 5);
    CHECK(static_cast<int>(PasteResult::kFailed) == 6);
    CHECK(static_cast<int>(FocusState::kReady) == 0);
    CHECK(static_cast<int>(FocusState::kNotInFront) == 1);
    CHECK(static_cast<int>(FocusState::kNoThreadInfo) == 2);
    CHECK(static_cast<int>(FocusState::kOtherActive) == 3);
    CHECK(static_cast<int>(FocusState::kNoFocus) == 4);
    CHECK(static_cast<int>(FocusState::kMoved) == 5);
    CHECK(static_cast<int>(FocusState::kNeverHeld) == 6);
    CHECK(static_cast<int>(FocusState::kModifierDown) == 7);
  }
  {
    // A good pick into Windows 11 Notepad (a XAML island, its focus on the
    // frame for 30 ms): every step, as the log shows it.
    D d;
    d.notepad_kind = D::Kind::kXamlIsland;
    d.frame_focus_ms = 30;
    std::vector<TraceEntry> trace;
    CHECK(RunPaste(d, "x", D::kNotepad, true, &trace) == PasteResult::kPasted);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 1", "pasteTraceSteady 150",
              "pasteTraceFocusOnFrame 0", "pasteTraceModifiers 0",
              "pasteTraceWatcher 0", "pasteTraceClipboard 0",
              "pasteTraceFocusState 0", "pasteTraceSent 4",
              "pasteTraceResult 0", "pasteTraceEnd 150"}));
    // Reviewer C2: a focus that is there at every look but never holds still
    // (Windows 11 Notepad's focus moving between its frame and the window
    // inside it every 50 ms). The wait ends at 600 ms with the last look
    // ready, and the trace said pasteTraceFocusState 0 next to a focus
    // time-out; it says 6, never held.
    D restless_ready;
    restless_ready.notepad_kind = D::Kind::kXamlIsland;
    restless_ready.focus_flip_ms = 50;
    trace.clear();
    CHECK(RunPaste(restless_ready, "x", D::kNotepad, true, &trace) ==
          PasteResult::kFocusTimeout);
    CHECK(!restless_ready.Did("send"));
    CHECK(SameTrace(
        trace, {"pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
                "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
                "pasteTraceFocusMoves 11", "pasteTraceSteady -1",
                "pasteTraceFocusState 6", "pasteTraceResult 2",
                "pasteTraceEnd 600"}));
    // A plain window, Ctrl still held for 80 ms after the focus held still.
    D held;
    held.modifiers_until_ms = 200;
    trace.clear();
    CHECK(RunPaste(held, "x", D::kNotepad, true, &trace) ==
          PasteResult::kPasted);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
              "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 80",
              "pasteTraceWatcher 0", "pasteTraceClipboard 0",
              "pasteTraceFocusState 0", "pasteTraceSent 4",
              "pasteTraceResult 0", "pasteTraceEnd 200"}));
    // Reviewer C1: a snippet's change the watcher skips without opening the
    // clipboard, so the trace says -1, not a time.
    D snippet;
    snippet.snippet = true;
    trace.clear();
    CHECK(RunPaste(snippet, "x", D::kNotepad, true, &trace) ==
          PasteResult::kPasted);
    CHECK(SameTrace(
        trace, {"pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
                "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
                "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
                "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 0",
                "pasteTraceWatcher -1", "pasteTraceClipboard 0",
                "pasteTraceFocusState 0", "pasteTraceSent 4",
                "pasteTraceResult 0", "pasteTraceEnd 120"}));
  }
  {
    // Reviewer C4: a pick that pasted writes 16 to 18 trace lines: 16, one
    // more when the clipboard was busy for a moment, and one more when
    // SendInput took both key-downs but not all of Ctrl+V.
    struct Size {
      int busy_until;  // another app has the clipboard open until then
      int inserted;    // key events SendInput takes, of 4
      size_t lines;
    };
    for (const Size& c : {Size{-1, 4, 16}, Size{200, 4, 17}, Size{-1, 2, 17},
                          Size{200, 3, 18}}) {
      D d;
      if (c.busy_until >= 0) {
        d.other_holds_from = 0;
        d.other_holds_until = c.busy_until;
      }
      d.insert_limits = {c.inserted};
      std::vector<TraceEntry> trace;
      CHECK(RunPaste(d, "x", D::kNotepad, true, &trace) ==
            PasteResult::kPasted);
      CHECK(trace.size() == c.lines);
    }
  }
  {
    // Failed picks, each with the step that says why.
    std::vector<TraceEntry> trace;
    // A focus that never holds still: seen at 20 ms, gone 12 times, none at
    // the last look; the "Copied" toast.
    D restless;
    for (int t = 50; t < 5000; t += 50) {
      restless.focus_gaps.push_back({t - 2, t + 3});
    }
    CHECK(RunPaste(restless, "x", D::kNotepad, true, &trace) ==
          PasteResult::kFocusTimeout);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 12", "pasteTraceSteady -1",
              "pasteTraceFocusState 4", "pasteTraceResult 2",
              "pasteTraceEnd 600"}));
    // Never in front (a hung app).
    D hung;
    hung.notepad_activates = false;
    trace.clear();
    CHECK(RunPaste(hung, "x", D::kNotepad, true, &trace) ==
          PasteResult::kFocusTimeout);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront -1", "pasteTraceFocus -1",
              "pasteTraceFocusMoves 0", "pasteTraceSteady -1",
              "pasteTraceFocusState 1", "pasteTraceResult 2",
              "pasteTraceEnd 500"}));
    // The focus moved inside after it held still on the frame.
    D moved;
    moved.notepad_kind = D::Kind::kXamlIsland;
    moved.frame_focus_ms = 150;
    moved.modifiers_until_ms = 200;
    trace.clear();
    CHECK(RunPaste(moved, "x", D::kNotepad, true, &trace) ==
          PasteResult::kFocusTimeout);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
              "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 80",
              "pasteTraceWatcher 0", "pasteTraceClipboard 0",
              "pasteTraceFocusState 5", "pasteTraceResult 2",
              "pasteTraceEnd 200"}));
    // Another window kept the clipboard open: copy only, with its error.
    D clipboard;
    clipboard.other_holds_from = 0;
    clipboard.other_holds_until = INT32_MAX;
    trace.clear();
    CHECK(RunPaste(clipboard, "x", D::kNotepad, true, &trace) ==
          PasteResult::kCopyOnly);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
              "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 0",
              "pasteTraceWatcher 0", "pasteTraceClipboard -1",
              "pasteTraceClipboardError 5", "pasteTraceResult 5",
              "pasteTraceEnd 320"}));
    // Windows took none of the keys: copy only, with its error.
    D blocked;
    blocked.insert_limits = {0};
    trace.clear();
    CHECK(RunPaste(blocked, "x", D::kNotepad, true, &trace) ==
          PasteResult::kCopyOnly);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
              "pasteTraceFocusOnFrame 1", "pasteTraceModifiers 0",
              "pasteTraceWatcher 0", "pasteTraceClipboard 0",
              "pasteTraceFocusState 0", "pasteTraceSent 0",
              "pasteTraceSendError 5", "pasteTraceResult 5",
              "pasteTraceEnd 120"}));
    // Ctrl held for ever.
    D ctrl;
    ctrl.modifiers_until_ms = INT32_MAX;
    trace.clear();
    CHECK(RunPaste(ctrl, "x", D::kNotepad, true, &trace) ==
          PasteResult::kCopyOnly);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{
              "pasteTraceWrite 0", "pasteTraceActivate 1", "pasteTraceHide 0",
              "pasteTraceLevel 0", "pasteTraceFront 20", "pasteTraceFocus 20",
              "pasteTraceFocusMoves 0", "pasteTraceSteady 120",
              "pasteTraceFocusOnFrame 1", "pasteTraceModifiers -1",
              "pasteTraceResult 5", "pasteTraceEnd 420"}));
  }
  {
    // The answers that come before any wait (reviewers L2 and L3), and the
    // ones with nothing to hand the focus to.
    std::vector<TraceEntry> trace;
    D copy;
    CHECK(RunPaste(copy, "x", D::kNotepad, false, &trace) ==
          PasteResult::kCopyOnly);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{"pasteTraceWrite 0", "pasteTraceActivate 1",
                                    "pasteTraceHide 0", "pasteTraceResult 5",
                                    "pasteTraceEnd 0"}));
    D admin;
    admin.notepad_level = kHighRid;
    trace.clear();
    CHECK(RunPaste(admin, "x", D::kNotepad, true, &trace) ==
          PasteResult::kTargetElevated);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{"pasteTraceWrite 0", "pasteTraceActivate 1",
                                    "pasteTraceHide 0", "pasteTraceLevel 1",
                                    "pasteTraceResult 4", "pasteTraceEnd 0"}));
    D unknown;
    unknown.notepad_level = 0;
    trace.clear();
    CHECK(RunPaste(unknown, "x", D::kNotepad, true, &trace) ==
          PasteResult::kCopyOnly);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{"pasteTraceWrite 0", "pasteTraceActivate 1",
                                    "pasteTraceHide 0", "pasteTraceLevel 2",
                                    "pasteTraceResult 5", "pasteTraceEnd 0"}));
    D none;
    trace.clear();
    CHECK(RunPaste(none, "x", 0, true, &trace) == PasteResult::kTargetGone);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{"pasteTraceWrite 0",
                                    "pasteTraceActivate -1", "pasteTraceHide 0",
                                    "pasteTraceResult 3", "pasteTraceEnd 0"}));
    D refused;
    refused.refuse_all = true;
    trace.clear();
    RunPaste(refused, "x", D::kNotepad, true, &trace);
    CHECK(trace.size() > 1 && trace[1].step == TraceStep::kActivate &&
          trace[1].value == 0);
    D failed;
    failed.write_ok = false;
    trace.clear();
    CHECK(RunPaste(failed, "x", D::kNotepad, true, &trace) ==
          PasteResult::kFailed);
    CHECK(TraceLines(trace) ==
          (std::vector<std::string>{"pasteTraceWrite -1",
                                    "pasteTraceActivate -1", "pasteTraceHide 0",
                                    "pasteTraceResult 6", "pasteTraceEnd 0"}));
  }
  {
    // Every desktop of the sweeps above: the trace is well formed, and the
    // flow does the same with it as without it.
    int cases = 0;
    for (D::Kind kind : {D::Kind::kPlain, D::Kind::kXamlIsland,
                         D::Kind::kConsole}) {
      for (int frame : {0, 30}) {
        for (int ms : {0, 15, 250, 505}) {
          for (int held : {-1, 150, 100000}) {
            for (int limit : {-1, 0, 1, 2}) {
              for (int clipboard_until : {-1, 300, 100000}) {
                const auto set = [&](D& d) {
                  d.notepad_kind = kind;
                  d.frame_focus_ms = frame;
                  d.activation_ms = ms;
                  d.modifiers_until_ms = held;
                  if (limit >= 0) d.insert_limits = {limit};
                  if (clipboard_until >= 0) {
                    d.other_holds_from = 0;
                    d.other_holds_until = clipboard_until;
                  }
                };
                D traced;
                set(traced);
                std::vector<TraceEntry> trace;
                const PasteResult r =
                    RunPaste(traced, "x", D::kNotepad, true, &trace);
                CHECK(WellFormed(trace, r));
                CHECK(!trace.empty() && trace.back().value == traced.now);
                // Reviewer C4: the size the docs give.
                if (r == PasteResult::kPasted) {
                  CHECK(trace.size() >= 16 && trace.size() <= 18);
                }
                D plain;
                set(plain);
                CHECK(RunPaste(plain, "x", D::kNotepad, true) == r);
                CHECK(plain.log == traced.log && plain.now == traced.now);
                CHECK(plain.pasted_into == traced.pasted_into);
                cases++;
              }
            }
          }
        }
      }
    }
    CHECK(cases == 3 * 2 * 4 * 3 * 4 * 3);
  }

  // ---- E1: Esc gives the focus back to the window that was in front ----
  {
    // The model sees E1. Esc with the history window hidden or minimised: the
    // old order put the picker away first, so Windows gave the foreground to
    // a window of its own choosing, and the activation asked for afterwards
    // came from a process that was no longer in front. It is refused,
    // Notepad's taskbar button flashes, and the focus stays elsewhere.
    for (RestoreShow off :
         {RestoreShow::kHide, RestoreShow::kMinimizedNoActivate}) {
      D old;
      OldOrderClose(old, off, D::kNotepad);
      old.Sleep(500);
      CHECK(old.Foreground() == D::kOther);
      CHECK(old.flashes == 1 && old.activated_by_hide == D::kOther);
      // The fix: Notepad is activated while the picker is still the
      // foreground window, then the picker goes. Windows chooses nothing and
      // nothing flashes; the picker leaves the screen at once.
      D d;
      NewClose(d, off, D::kNotepad);
      CHECK(d.log == (std::vector<std::string>{"activate", "put away"}));
      CHECK(d.hidden_at == 0);
      d.Sleep(500);
      CHECK(d.Foreground() == D::kNotepad);
      CHECK(d.flashes == 0 && d.activated_by_hide == 0);
    }
  }
  {
    // Esc with the history window on screen: it comes back without being
    // activated, so the picker is still the foreground window after the
    // restore, and Notepad is activated after it and ends in front of it.
    // Activating Notepad first would let the restore put the history window
    // over Notepad whenever Notepad activates before the restore moves the
    // window (rule 5; here at once).
    for (int ms : {0, 1, 15, 60}) {
      D d;
      d.activation_ms = ms;
      NewClose(d, RestoreShow::kShowNoActivate, D::kNotepad);
      CHECK(d.log == (std::vector<std::string>{"put away", "activate"}));
      d.Sleep(500);
      CHECK(d.Foreground() == D::kNotepad);
      CHECK(d.history_on_screen && d.NotepadInFrontOfHistory());
      CHECK(d.flashes == 0 && d.activated_by_hide == 0);
    }
    D first;
    first.activation_ms = 0;
    AlwaysActivateFirstClose(first, RestoreShow::kShowNoActivate, D::kNotepad);
    first.Sleep(500);
    CHECK(first.Foreground() == D::kNotepad);
    CHECK(!first.NotepadInFrontOfHistory());
  }
  {
    // Every desktop and every way the history window comes back: Notepad ends
    // in front, nothing flashes, Windows chooses nothing, and Notepad is in
    // front of the history window when that is on screen. The old order lost
    // the focus exactly when the picker went off the screen, Windows picked
    // another window and refused the late call.
    int cases = 0;
    for (RestoreShow show :
         {RestoreShow::kHide, RestoreShow::kMinimizedNoActivate,
          RestoreShow::kShowNoActivate}) {
      const bool off = show != RestoreShow::kShowNoActivate;
      for (uintptr_t next : {D::kOther, D::kNotepad, uintptr_t(0)}) {
        for (bool refused : {true, false}) {
          for (int ms : {0, 1, 15, 60}) {
            D d;
            d.next_on_hide = next;
            d.background_refused = refused;
            d.activation_ms = ms;
            NewClose(d, show, D::kNotepad);
            d.Sleep(500);
            CHECK(d.Foreground() == D::kNotepad);
            CHECK(d.flashes == 0 && d.activated_by_hide == 0);
            if (off) {
              CHECK(d.hidden_at == 0);
            } else {
              CHECK(d.NotepadInFrontOfHistory());
            }
            D old;
            old.next_on_hide = next;
            old.background_refused = refused;
            old.activation_ms = ms;
            OldOrderClose(old, show, D::kNotepad);
            old.Sleep(500);
            CHECK((old.Foreground() == D::kNotepad) ==
                  !(off && next == D::kOther && refused));
            cases++;
          }
        }
      }
    }
    CHECK(cases == 3 * 3 * 2 * 4);
  }
  {
    // No window to go back to (Kusunga itself was in front, or the window is
    // gone): the picker is only put away, and nothing is activated by us.
    for (RestoreShow show : {RestoreShow::kHide, RestoreShow::kShowActivate}) {
      D d;
      NewClose(d, show, 0);
      CHECK(d.log == (std::vector<std::string>{"put away"}));
    }
    // The restores that take the picker off the screen.
    CHECK(TakesPickerOffScreen(RestoreShow::kHide));
    CHECK(TakesPickerOffScreen(RestoreShow::kMinimizedNoActivate));
    CHECK(!TakesPickerOffScreen(RestoreShow::kShowNoActivate));
    CHECK(!TakesPickerOffScreen(RestoreShow::kShowActivate));
    CHECK(!TakesPickerOffScreen(RestoreShow::kShowMaximizedActivate));
  }

  if (failures == 0) std::printf("all picker policy checks passed\n");
  return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
