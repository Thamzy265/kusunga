#include "picker_bridge.h"

#include <dwmapi.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <shellscalingapi.h>

#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "clipboard_bridge.h"
#include "clipboard_policy.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr char kPickerChannel[] = "com.wnasoni.kusunga/picker";
constexpr UINT_PTR kOpenTimerId = 0x4B53;  // the 300 ms fallback
constexpr UINT kOpenFallbackMs = 300;

const EncodableValue* Find(const EncodableMap* map, const char* key) {
  if (!map) return nullptr;
  auto it = map->find(EncodableValue(key));
  return it == map->end() ? nullptr : &it->second;
}

// The integrity level (RID) of a process, or 0 if it cannot be read. A medium
// process cannot open the token of a higher-level (administrator) process:
// "access denied" therefore means "higher", and is reported as such, so that
// the right message is shown.
uint32_t IntegrityOf(HANDLE process) {
  HANDLE token = nullptr;
  if (!::OpenProcessToken(process, TOKEN_QUERY, &token)) {
    return ::GetLastError() == ERROR_ACCESS_DENIED ? kusunga::kHighRid : 0;
  }
  DWORD size = 0;
  ::GetTokenInformation(token, TokenIntegrityLevel, nullptr, 0, &size);
  uint32_t rid = 0;
  if (size > 0) {
    std::vector<BYTE> buffer(size);
    if (::GetTokenInformation(token, TokenIntegrityLevel, buffer.data(), size,
                              &size)) {
      auto* label = reinterpret_cast<TOKEN_MANDATORY_LABEL*>(buffer.data());
      const DWORD count = *::GetSidSubAuthorityCount(label->Label.Sid);
      if (count > 0) rid = *::GetSidSubAuthority(label->Label.Sid, count - 1);
    }
  }
  ::CloseHandle(token);
  return rid;
}

bool IsOurWindow(HWND window) {
  DWORD pid = 0;
  ::GetWindowThreadProcessId(window, &pid);
  return pid == ::GetCurrentProcessId();
}

std::string ClassNameOf(HWND window) {
  char name[256] = {0};
  const int n = ::GetClassNameA(window, name, 255);
  return n > 0 ? std::string(name, static_cast<size_t>(n)) : std::string();
}

// The Windows calls that put the history window back; kusunga::RunRestore
// gives their order (W5).
class WinRestorePlatform : public kusunga::RestorePlatform {
 public:
  WinRestorePlatform(HWND window, LONG_PTR ex_style, kusunga::Rect rect)
      : window_(window), ex_style_(ex_style), rect_(rect) {}

  uintptr_t Style() override {
    return static_cast<uintptr_t>(::GetWindowLongPtr(window_, GWL_STYLE));
  }

  void SetStyles(uintptr_t style) override {
    ::SetWindowLongPtr(window_, GWL_STYLE, static_cast<LONG_PTR>(style));
    ::SetWindowLongPtr(window_, GWL_EXSTYLE, ex_style_);
  }

  void MoveToSaved() override {
    ::SetWindowPos(window_, HWND_NOTOPMOST, rect_.left, rect_.top,
                   rect_.Width(), rect_.Height(),
                   SWP_NOACTIVATE | SWP_FRAMECHANGED);
  }

  void Show(kusunga::RestoreShow show) override {
    switch (show) {
      case kusunga::RestoreShow::kHide:
        ::ShowWindow(window_, SW_HIDE);
        break;
      case kusunga::RestoreShow::kMinimizedNoActivate:
        ::ShowWindow(window_, SW_SHOWMINNOACTIVE);
        break;
      case kusunga::RestoreShow::kShowNoActivate:
        ::ShowWindow(window_, SW_SHOWNOACTIVATE);
        break;
      case kusunga::RestoreShow::kShowActivate:
        ::ShowWindow(window_, SW_SHOW);
        ::SetForegroundWindow(window_);
        break;
      case kusunga::RestoreShow::kShowMaximizedActivate:
        ::ShowWindow(window_, SW_SHOWMAXIMIZED);
        ::SetForegroundWindow(window_);
        break;
    }
  }

 private:
  HWND window_;
  LONG_PTR ex_style_;
  kusunga::Rect rect_;
};

}  // namespace

// What the paste flow needs from Windows.
class WinPastePlatform : public kusunga::PastePlatform {
 public:
  WinPastePlatform(PickerBridge* bridge, HWND window, UINT format_own,
                   kusunga::OwnClipboardChanges* own, bool skip_history,
                   ClipboardBridge* watcher)
      : bridge_(bridge),
        window_(window),
        format_own_(format_own),
        own_(own),
        skip_history_(skip_history),
        watcher_(watcher) {}

  bool WriteClipboard(const std::string& text) override {
    // A snippet (skip history, PM decision D1) records the change it makes,
    // so the watcher does not add it to history.
    return WriteClipboardText(window_, format_own_, text,
                              skip_history_ ? own_ : nullptr);
  }

  void HidePicker() override { bridge_->HidePickerForPaste(); }

  bool IsUsableTarget(uintptr_t window) override {
    HWND hwnd = reinterpret_cast<HWND>(window);
    if (!::IsWindow(hwnd) || IsOurWindow(hwnd)) return false;
    return !kusunga::IsShellWindowClass(ClassNameOf(hwnd));
  }

  bool Activate(uintptr_t window) override {
    HWND hwnd = reinterpret_cast<HWND>(window);
    if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
    const BOOL accepted = ::SetForegroundWindow(hwnd);
    return accepted != FALSE;
  }

  uintptr_t Foreground() override {
    return reinterpret_cast<uintptr_t>(::GetForegroundWindow());
  }

  // The foreground thread's active window and the window with its keyboard
  // focus (W7); the flow compares them with the window it waits for.
  // GetGUIThreadInfo is asked about the foreground thread (idThread 0), whose
  // input queue gets the keys, not about the thread GetWindowThreadProcessId
  // names: for a console window in the Windows Console Host, that is the
  // console's client (cmd, PowerShell), which has no input queue (reviewer
  // M1).
  bool ForegroundFocus(uintptr_t* active, uintptr_t* focus) override {
    GUITHREADINFO info{};
    info.cbSize = static_cast<DWORD>(sizeof(info));
    if (!::GetGUIThreadInfo(0, &info)) return false;
    *active = reinterpret_cast<uintptr_t>(info.hwndActive);
    *focus = reinterpret_cast<uintptr_t>(info.hwndFocus);
    return true;
  }

  uint32_t OwnIntegrity() override { return IntegrityOf(::GetCurrentProcess()); }

  uint32_t TargetIntegrity(uintptr_t window) override {
    DWORD pid = 0;
    ::GetWindowThreadProcessId(reinterpret_cast<HWND>(window), &pid);
    if (pid == 0) return 0;
    HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) {
      return ::GetLastError() == ERROR_ACCESS_DENIED ? kusunga::kHighRid : 0;
    }
    const uint32_t level = IntegrityOf(process);
    ::CloseHandle(process);
    return level;
  }

  bool ModifiersDown() override {
    for (int vk : {VK_CONTROL, VK_SHIFT, VK_MENU, VK_LWIN, VK_RWIN}) {
      if (::GetAsyncKeyState(vk) & 0x8000) return true;
    }
    return false;
  }

  // Kusunga's own watcher (ClipboardBridge) reads the pick now, so it is not
  // the one holding the clipboard open when the app pastes (W7).
  bool ReadClipboardChange() override {
    return watcher_ != nullptr && watcher_->ReadChangeNow();
  }

  // OpenClipboard fails while another window has the clipboard open. It is
  // closed again at once: nothing is read or changed, so no
  // WM_CLIPBOARDUPDATE follows.
  bool ClipboardFree(uint32_t* error) override {
    if (!::OpenClipboard(window_)) {
      *error = ::GetLastError();
      return false;
    }
    ::CloseClipboard();
    return true;
  }

  // The physical key that makes [vk] in Kusunga's keyboard layout.
  uint16_t ScanCode(uint32_t vk) override {
    return static_cast<uint16_t>(::MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
  }

  // Each key goes in with its virtual key, which is what apps read, and its
  // scan code, for apps that read that too (a real key press carries both).
  // Never KEYEVENTF_SCANCODE: Windows would then ignore the virtual key.
  int SendKeys(const kusunga::KeyEvent* keys, int count,
               uint32_t* error) override {
    std::vector<INPUT> inputs(static_cast<size_t>(count));
    for (int i = 0; i < count; i++) {
      INPUT& input = inputs[static_cast<size_t>(i)];
      input.type = INPUT_KEYBOARD;
      input.ki.wVk = static_cast<WORD>(keys[i].vk);
      input.ki.wScan = keys[i].scan;
      input.ki.dwFlags = keys[i].up ? KEYEVENTF_KEYUP : 0;
    }
    const UINT sent = ::SendInput(static_cast<UINT>(count), inputs.data(),
                                  sizeof(INPUT));
    if (sent < static_cast<UINT>(count)) *error = ::GetLastError();
    return static_cast<int>(sent);
  }

  void Sleep(int ms) override { ::Sleep(static_cast<DWORD>(ms)); }
  int NowMs() override { return static_cast<int>(::GetTickCount64() & 0x7FFFFFFF); }

 private:
  PickerBridge* bridge_;
  HWND window_;
  UINT format_own_;
  kusunga::OwnClipboardChanges* own_;
  bool skip_history_;
  ClipboardBridge* watcher_;
};

PickerBridge::PickerBridge(flutter::BinaryMessenger* messenger, HWND window,
                           kusunga::OwnClipboardChanges* own)
    : window_(window), own_(own) {
  format_own_ = ::RegisterClipboardFormatW(L"com.wnasoni.kusunga.self");
  const auto& codec = flutter::StandardMethodCodec::GetInstance();
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, kPickerChannel, &codec);
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleCall(call, std::move(result));
      });
}

PickerBridge::~PickerBridge() {
  UnregisterShortcut();
  ::KillTimer(window_, kOpenTimerId);
}

void PickerBridge::HandleCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  const std::string& method = call.method_name();

  if (method == "registerShortcut") {
    const auto* key = Find(args, "key");
    const auto* mods = Find(args, "modifiers");
    const std::string* key_text = key ? std::get_if<std::string>(key) : nullptr;
    const EncodableList* list =
        mods ? std::get_if<EncodableList>(mods) : nullptr;
    if (!key_text || !list) {
      result->Success(EncodableValue("invalid"));
      return;
    }
    std::vector<std::string> names;
    for (const auto& item : *list) {
      const std::string* name = std::get_if<std::string>(&item);
      if (!name) {
        result->Success(EncodableValue("invalid"));
        return;
      }
      names.push_back(*name);
    }
    result->Success(EncodableValue(RegisterShortcut(*key_text, names)));
  } else if (method == "unregisterShortcut") {
    UnregisterShortcut();
    result->Success();
  } else if (method == "openPicker") {
    BeginOpen();
    result->Success();
  } else if (method == "closePicker") {
    ClosePicker();
    result->Success();
  } else if (method == "paste") {
    const auto* text = Find(args, "text");
    const auto* post = Find(args, "post");
    const std::string* text_value =
        text ? std::get_if<std::string>(text) : nullptr;
    if (!text_value) {
      result->Success(EncodableValue("failed"));
      return;
    }
    const bool* post_flag = post ? std::get_if<bool>(post) : nullptr;
    const bool send = post_flag ? *post_flag : true;
    const auto* skip = Find(args, "skipHistory");
    const bool* skip_flag = skip ? std::get_if<bool>(skip) : nullptr;
    const bool skip_history = skip_flag ? *skip_flag : false;
    result->Success(
        EncodableValue(RunPasteFlow(*text_value, send, skip_history)));
  } else if (method == "showToast") {
    ShowToast();
    result->Success();
  } else if (method == "hideToast") {
    HideToast();
    result->Success();
  } else if (method == "permissionSnapshot") {
    // A Mac-only diagnostic (the Mac privacy permissions): no answer here.
    result->Success();
  } else if (method == "canPost" || method == "requestPostAccess") {
    // Windows needs no permission to send keys (administrator windows are
    // handled in the paste flow).
    result->Success(EncodableValue(true));
  } else {
    result->NotImplemented();
  }
}

// ---- The shortcut ----

const char* PickerBridge::RegisterShortcut(
    const std::string& key, const std::vector<std::string>& modifiers) {
  uint32_t vk = 0;
  uint32_t mods = 0;
  if (!kusunga::ParseKey(key, &vk) ||
      !kusunga::ParseModifiers(modifiers, &mods) ||
      !kusunga::IsUsableShortcut(mods)) {
    return kusunga::HotKeyAnswer(kusunga::HotKeyResult::kInvalid);
  }
  if (hotkey_id_ != 0 && vk == hotkey_vk_ && mods == hotkey_mods_) {
    return kusunga::HotKeyAnswer(kusunga::HotKeyResult::kOk);
  }
  // The new shortcut is registered before the old one is released, so a
  // refused one never leaves the user without a shortcut.
  const int new_id = hotkey_id_ == 1 ? 2 : 1;
  if (!::RegisterHotKey(window_, new_id, mods | MOD_NOREPEAT, vk)) {
    return kusunga::HotKeyAnswer(::GetLastError() == ERROR_HOTKEY_ALREADY_REGISTERED
                                     ? kusunga::HotKeyResult::kTaken
                                     : kusunga::HotKeyResult::kInvalid);
  }
  if (hotkey_id_ != 0) ::UnregisterHotKey(window_, hotkey_id_);
  hotkey_id_ = new_id;
  hotkey_vk_ = vk;
  hotkey_mods_ = mods;
  return kusunga::HotKeyAnswer(kusunga::HotKeyResult::kOk);
}

void PickerBridge::UnregisterShortcut() {
  if (hotkey_id_ != 0) ::UnregisterHotKey(window_, hotkey_id_);
  hotkey_id_ = 0;
  hotkey_vk_ = 0;
  hotkey_mods_ = 0;
}

std::optional<LRESULT> PickerBridge::HandleMessage(UINT message, WPARAM wparam,
                                                   LPARAM lparam) {
  switch (message) {
    case WM_GETMINMAXINFO:
      // The history window has a minimum size (360 x 400 points); the picker
      // and the toast are smaller, so while they show there is no minimum.
      // On Windows the minimum is set only here, not through nativeapi
      // (reviewer F2): nativeapi answers this message itself, before this
      // window procedure sees it, so its minimum would also hold for the
      // picker and the toast.
      if (lparam != 0) {
        const kusunga::TrackSize smallest = kusunga::MinTrackSize(
            mode_ != Mode::kNormal,
            kusunga::ScaleFromDpi(::GetDpiForWindow(window_)));
        auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
        info->ptMinTrackSize.x = smallest.width;
        info->ptMinTrackSize.y = smallest.height;
        return 0;
      }
      break;
    case WM_HOTKEY:
      if (hotkey_id_ != 0 && static_cast<int>(wparam) == hotkey_id_) {
        BeginOpen();
        return 0;
      }
      break;
    case WM_TIMER:
      if (wparam == kOpenTimerId) {
        ShowPendingPicker();
        return 0;
      }
      break;
    case WM_ACTIVATE:
      // The picker lost focus (a click outside, another window came forward).
      // The message still goes on to the default handling.
      if (LOWORD(wparam) == WA_INACTIVE) WindowDeactivated();
      break;
  }
  return std::nullopt;
}

// ---- Opening, closing and the window shapes ----

void PickerBridge::BeginOpen() {
  if (pasting_ || open_pending_ || mode_ == Mode::kPicker) return;
  HWND front = ::GetForegroundWindow();
  target_ = (front && !IsOurWindow(front)) ? front : nullptr;
  open_pending_ = true;
  // Dart switches the window to the picker first; if it does not answer, the
  // picker is shown after 300 ms anyway.
  ::SetTimer(window_, kOpenTimerId, kOpenFallbackMs, nullptr);
  channel_->InvokeMethod(
      "shortcutPressed", nullptr,
      std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
          [this](const EncodableValue*) { ShowPendingPicker(); },
          [this](const std::string&, const std::string&, const EncodableValue*) {
            ShowPendingPicker();
          },
          [this]() { ShowPendingPicker(); }));
}

void PickerBridge::ShowPendingPicker() {
  if (!open_pending_) return;
  open_pending_ = false;
  ::KillTimer(window_, kOpenTimerId);
  EnterPicker();
}

kusunga::Rect PickerBridge::WorkAreaAtPointer(double* scale) const {
  POINT pointer{0, 0};
  ::GetCursorPos(&pointer);
  HMONITOR monitor = ::MonitorFromPoint(pointer, MONITOR_DEFAULTTONEAREST);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  kusunga::Rect work{0, 0, 1280, 800};
  if (monitor && ::GetMonitorInfo(monitor, &info)) {
    work = kusunga::Rect{info.rcWork.left, info.rcWork.top, info.rcWork.right,
                         info.rcWork.bottom};
  }
  // The scale of the screen the pointer is on (not the one the window was on).
  UINT dpi_x = 0;
  UINT dpi_y = 0;
  if (!monitor ||
      FAILED(::GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y))) {
    dpi_x = ::GetDpiForWindow(window_);
  }
  *scale = kusunga::ScaleFromDpi(dpi_x);
  return work;
}

void PickerBridge::SaveWindow() {
  if (saved_) return;
  saved_style_ = ::GetWindowLongPtr(window_, GWL_STYLE);
  saved_ex_style_ = ::GetWindowLongPtr(window_, GWL_EXSTYLE);
  saved_placement_ = WINDOWPLACEMENT{};
  saved_placement_.length = sizeof(saved_placement_);
  ::GetWindowPlacement(window_, &saved_placement_);
  // The rectangle to come back to, in screen coordinates (W4). The placement's
  // rcNormalPosition is relative to the primary work area.
  RECT window_rect{};
  ::GetWindowRect(window_, &window_rect);
  RECT work{};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work, 0);
  const kusunga::Rect screen_rect = kusunga::RectToRestore(
      !::IsIconic(window_) && !::IsZoomed(window_),
      kusunga::Rect{window_rect.left, window_rect.top, window_rect.right,
                    window_rect.bottom},
      kusunga::Rect{saved_placement_.rcNormalPosition.left,
                    saved_placement_.rcNormalPosition.top,
                    saved_placement_.rcNormalPosition.right,
                    saved_placement_.rcNormalPosition.bottom},
      work.left, work.top);
  saved_rect_ = screen_rect;
  saved_maximised_ = ::IsZoomed(window_) != FALSE;
  saved_visible_ = ::IsWindowVisible(window_) != FALSE;
  saved_minimised_ = ::IsIconic(window_) != FALSE;
  saved_ = true;
}

// How the history window comes back from the picker or the toast: what
// DecideRestoreShow says for the state saved when they opened. The bridge's
// only DecideRestoreShow, so Esc gives RunClose and the restore one answer
// (reviewer L4).
kusunga::RestoreShow PickerBridge::RestoreShowFor(bool show_manage,
                                                  bool activate) const {
  return kusunga::DecideRestoreShow(saved_visible_, saved_minimised_,
                                    show_manage, activate, saved_maximised_);
}

// Puts the style and the position back (not with SetWindowPlacement, which
// would show a hidden window and activate it), then shows or hides the window
// as [show] (RestoreShowFor) says. kusunga::RunRestore gives the order: a
// window that ends hidden or minimised is hidden first, and the style never
// changes WS_VISIBLE behind Windows' back (W5, R2). Without WS_MINIMIZE /
// WS_MAXIMIZE: the window is put at its normal rectangle, and those states
// come from the show command.
void PickerBridge::RestoreWindow(kusunga::RestoreShow show) {
  if (!saved_) return;
  saved_ = false;
  WinRestorePlatform platform(window_, saved_ex_style_, saved_rect_);
  kusunga::RunRestore(platform, static_cast<uintptr_t>(saved_style_), show);
}

void PickerBridge::ApplySmallShape(kusunga::Rect frame, bool no_activate) {
  if (::IsZoomed(window_) || ::IsIconic(window_)) {
    ::ShowWindow(window_,
                 kusunga::ShowCommandToOpenSmallWindow(no_activate) ==
                         kusunga::ShowCommand::kShowNoActivate
                     ? SW_SHOWNOACTIVATE
                     : SW_RESTORE);
  }
  LONG_PTR style = static_cast<LONG_PTR>(
      kusunga::StyleForRestore(static_cast<uintptr_t>(saved_style_)));
  style &= ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW);
  style |= WS_POPUP;
  LONG_PTR ex_style = saved_ex_style_ | WS_EX_TOOLWINDOW;  // no taskbar button
  if (no_activate) ex_style |= WS_EX_NOACTIVATE;
  ::SetWindowLongPtr(window_, GWL_STYLE, style);
  ::SetWindowLongPtr(window_, GWL_EXSTYLE, ex_style);
  // Rounded corners where Windows 11 supports it (ignored elsewhere).
  const int corner = 2;  // DWMWCP_ROUND
  ::DwmSetWindowAttribute(window_, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */,
                          &corner, sizeof(corner));
  UINT flags = SWP_FRAMECHANGED | SWP_SHOWWINDOW;
  if (no_activate) flags |= SWP_NOACTIVATE;
  ::SetWindowPos(window_, HWND_TOPMOST, frame.left, frame.top, frame.Width(),
                 frame.Height(), flags);
}

void PickerBridge::EnterPicker() {
  if (mode_ == Mode::kNormal) {
    manage_was_visible_ = ::IsWindowVisible(window_) && !::IsIconic(window_);
  } else if (mode_ == Mode::kToast) {
    manage_was_visible_ = false;
  }
  SaveWindow();
  mode_ = Mode::kPicker;
  double scale = 1.0;
  const kusunga::Rect work = WorkAreaAtPointer(&scale);
  ApplySmallShape(kusunga::PickerFrame(work, scale), false);
  ::SetForegroundWindow(window_);
}

void PickerBridge::LeavePicker(kusunga::RestoreShow show) {
  if (mode_ != Mode::kPicker) return;
  mode_ = Mode::kNormal;
  RestoreWindow(show);
}

void PickerBridge::HidePickerForPaste() {
  LeavePicker(RestoreShowFor(false, false));
}

// Esc: the history window comes back without being activated and the window
// the user was in gets the focus back (Kusunga only if it was in front).
// kusunga::RunClose gives the order (E1): when the picker goes off the screen,
// that window is activated first, so Windows never hands the activation to a
// window of its own choosing. How the history window comes back is decided
// once, and RunClose and the restore both get that answer (reviewer L4).
// closing_ makes WindowDeactivated leave the picker to Esc when that
// activation sends it WA_INACTIVE.
void PickerBridge::ClosePicker() {
  if (mode_ != Mode::kPicker) return;
  HWND previous = target_;
  const bool has_target =
      previous && ::IsWindow(previous) && !IsOurWindow(previous);
  const kusunga::ClosePlan plan =
      kusunga::PlanClose(manage_was_visible_, has_target);
  const kusunga::RestoreShow show =
      RestoreShowFor(plan.show_manage, plan.activate_kusunga);
  closing_ = true;
  kusunga::RunClose(
      show,
      plan.reactivate_target ? reinterpret_cast<uintptr_t>(previous)
                             : uintptr_t{0},
      [](uintptr_t window) {
        HWND hwnd = reinterpret_cast<HWND>(window);
        if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
        ::SetForegroundWindow(hwnd);
      },
      [this, show] { LeavePicker(show); });
  closing_ = false;
  target_ = nullptr;
}

void PickerBridge::WindowDeactivated() {
  if (mode_ != Mode::kPicker || pasting_ || closing_) return;
  LeavePicker(RestoreShowFor(manage_was_visible_, false));
  target_ = nullptr;
  channel_->InvokeMethod("dismissed", nullptr);
}

void PickerBridge::ShowToast() {
  if (mode_ == Mode::kPicker) return;
  SaveWindow();
  mode_ = Mode::kToast;
  POINT pointer{0, 0};
  ::GetCursorPos(&pointer);
  double scale = 1.0;
  const kusunga::Rect work = WorkAreaAtPointer(&scale);
  ApplySmallShape(kusunga::ToastFrame(pointer.x, pointer.y, work, scale), true);
}

void PickerBridge::HideToast() {
  if (mode_ != Mode::kToast) return;
  mode_ = Mode::kNormal;
  RestoreWindow(RestoreShowFor(false, false));
}

// kusunga::RunPaste activates the remembered window while the picker still
// shows (W7), so the picker gets WA_INACTIVE in the middle of the flow:
// pasting_ makes WindowDeactivated leave the picker to the flow, which hides
// it right after.
std::string PickerBridge::RunPasteFlow(const std::string& text, bool post,
                                       bool skip_history) {
  pasting_ = true;
  WinPastePlatform platform(this, window_, format_own_, own_, skip_history,
                            watcher_);
  std::vector<kusunga::TraceEntry> trace;
  const kusunga::PasteResult result = kusunga::RunPaste(
      platform, text, reinterpret_cast<uintptr_t>(target_), post, &trace);
  target_ = nullptr;
  pasting_ = false;
  // Dart logs the trace in debug builds only (kDebugMode), so only they send
  // it (reviewer C4). Release and profile builds define NDEBUG: CMake's
  // release flags have /DNDEBUG, and windows/CMakeLists.txt gives profile
  // builds the release flags.
#ifndef NDEBUG
  SendPasteTrace(trace);
#endif
  return kusunga::PasteResultName(result);
}

// The paste trace for Dart's log (W7): each step's log code and its number,
// nothing else. Sent in debug builds only (see RunPasteFlow).
void PickerBridge::SendPasteTrace(
    const std::vector<kusunga::TraceEntry>& trace) {
  EncodableList steps;
  for (const kusunga::TraceEntry& entry : trace) {
    steps.push_back(EncodableValue(EncodableList{
        EncodableValue(kusunga::TraceStepName(entry.step)),
        EncodableValue(static_cast<int32_t>(entry.value))}));
  }
  channel_->InvokeMethod(
      "pasteTrace", std::make_unique<EncodableValue>(std::move(steps)));
}
