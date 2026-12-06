#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  clipboard_bridge_ = std::make_unique<ClipboardBridge>(
      flutter_controller_->engine()->messenger(), GetHandle(), &own_changes_);
  picker_bridge_ = std::make_unique<PickerBridge>(
      flutter_controller_->engine()->messenger(), GetHandle(), &own_changes_);
  // The paste flow has the watcher read a pick before it sends Ctrl+V (W7).
  // The picker bridge is destroyed first (OnDestroy).
  picker_bridge_->SetClipboardWatcher(clipboard_bridge_.get());
  typed_shortcut_bridge_ = std::make_unique<TypedShortcutBridge>(
      flutter_controller_->engine()->messenger(), GetHandle(), &own_changes_);
  login_item_bridge_ = std::make_unique<LoginItemBridge>(
      flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // A login start (--login, M1.7 D5 A) stays in the tray.
    if (!start_hidden_) this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  login_item_bridge_ = nullptr;
  typed_shortcut_bridge_ = nullptr;
  picker_bridge_ = nullptr;
  clipboard_bridge_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (picker_bridge_) {
    std::optional<LRESULT> result =
        picker_bridge_->HandleMessage(message, wparam, lparam);
    if (result) {
      return *result;
    }
  }

  if (typed_shortcut_bridge_) {
    std::optional<LRESULT> result =
        typed_shortcut_bridge_->HandleMessage(message, wparam, lparam);
    if (result) {
      return *result;
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (clipboard_bridge_) {
    std::optional<LRESULT> result =
        clipboard_bridge_->HandleMessage(message, wparam, lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
