#ifndef RUNNER_PICKER_BRIDGE_H_
#define RUNNER_PICKER_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "clipboard_policy.h"
#include "picker_policy.h"

class ClipboardBridge;

// Connects the picker to Dart: the global shortcut (RegisterHotKey), the
// window shapes and the paste flow. The rules (keys, placement, focus and
// administrator checks) are in picker_policy.h and tested without Windows.
//
// Method channel "com.wnasoni.kusunga/picker" (see
// lib/picker/channel_picker_port.dart):
//  - Dart calls "registerShortcut" {key, modifiers} (answers "ok", "taken" or
//    "invalid"), "unregisterShortcut", "openPicker", "closePicker",
//    "paste" {text, post, skipHistory} (answers a PasteResult name; with
//    skipHistory, a snippet, the change is not added to history), "showToast",
//    "hideToast", "canPost" and "requestPostAccess" (both always true here),
//    "permissionSnapshot" (no answer: a Mac-only diagnostic);
//  - native calls "shortcutPressed" (and shows the picker once Dart has
//    answered, or after 300 ms) and "dismissed"; in debug builds, after each
//    paste it calls "pasteTrace" [[name, number], ...], what the flow did
//    step by step (W7: kusunga::TraceStep, log codes and numbers only).
// The window that had focus is remembered by handle only, in memory, from the
// moment the shortcut is pressed until the picker is gone. It is never stored
// or logged.
class PickerBridge {
 public:
  // [own] is shared with the clipboard watcher and outlives both bridges.
  PickerBridge(flutter::BinaryMessenger* messenger, HWND window,
               kusunga::OwnClipboardChanges* own);
  ~PickerBridge();

  PickerBridge(const PickerBridge&) = delete;
  PickerBridge& operator=(const PickerBridge&) = delete;

  // Handles WM_HOTKEY, WM_TIMER (the 300 ms fallback), WM_ACTIVATE (the
  // picker lost focus) and WM_GETMINMAXINFO (the history window's minimum
  // size, none while the picker or the toast shows). It runs before Flutter's
  // own handling. Returns the result if the message was handled.
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam);

  // Called by the paste flow to hide the picker.
  void HidePickerForPaste();

  // The clipboard watcher, which the paste flow asks to read the pick before
  // it sends Ctrl+V (W7). Set once both bridges exist; the watcher outlives
  // this bridge.
  void SetClipboardWatcher(ClipboardBridge* watcher) { watcher_ = watcher; }

 private:
  enum class Mode { kNormal, kPicker, kToast };

  void HandleCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  const char* RegisterShortcut(const std::string& key,
                               const std::vector<std::string>& modifiers);
  void UnregisterShortcut();

  void BeginOpen();
  void ShowPendingPicker();
  void EnterPicker();
  void LeavePicker(kusunga::RestoreShow show);
  void ClosePicker();
  void WindowDeactivated();
  void ShowToast();
  void HideToast();

  void SaveWindow();
  kusunga::RestoreShow RestoreShowFor(bool show_manage, bool activate) const;
  void RestoreWindow(kusunga::RestoreShow show);
  void ApplySmallShape(kusunga::Rect frame, bool no_activate);
  kusunga::Rect WorkAreaAtPointer(double* scale) const;

  std::string RunPasteFlow(const std::string& text, bool post,
                           bool skip_history);
  void SendPasteTrace(const std::vector<kusunga::TraceEntry>& trace);

  HWND window_;
  kusunga::OwnClipboardChanges* own_;
  ClipboardBridge* watcher_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  Mode mode_ = Mode::kNormal;
  bool manage_was_visible_ = false;
  bool pasting_ = false;
  bool closing_ = false;  // Esc is handing the focus back (ClosePicker, E1)
  bool open_pending_ = false;
  HWND target_ = nullptr;

  bool saved_ = false;
  LONG_PTR saved_style_ = 0;
  LONG_PTR saved_ex_style_ = 0;
  WINDOWPLACEMENT saved_placement_{};
  kusunga::Rect saved_rect_{0, 0, 0, 0};  // screen coordinates
  bool saved_maximised_ = false;
  bool saved_visible_ = false;
  bool saved_minimised_ = false;

  int hotkey_id_ = 0;  // 0: none; otherwise 1 or 2 (the new one is registered
                       // under the other number before the old is released)
  uint32_t hotkey_vk_ = 0;
  uint32_t hotkey_mods_ = 0;
  UINT format_own_ = 0;
};

#endif  // RUNNER_PICKER_BRIDGE_H_
