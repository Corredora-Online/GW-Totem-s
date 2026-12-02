#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "windows_hardware_bridge.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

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
  hardware_bridge_ = std::make_unique<WindowsHardwareBridge>(
      flutter_controller_->engine(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  hardware_bridge_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WindowsHardwareBridge::kAdminExitMessage) {
    SetQuitExitCode(42);
    DestroyWindow(hwnd);
    return 0;
  }
  if (message == WindowsHardwareBridge::kDispatchMessage) {
    if (hardware_bridge_) hardware_bridge_->DispatchPending();
    return 0;
  }
  if (hardware_bridge_ && hardware_bridge_->kiosk_enabled()) {
    // Keep Windows Photos screen saver and display sleep from covering the
    // app's own standby video while the kiosk account is active.
    if (message == WM_SYSCOMMAND &&
        ((wparam & 0xFFF0) == SC_SCREENSAVE ||
         (wparam & 0xFFF0) == SC_MONITORPOWER)) return 0;
  }
  if (hardware_bridge_ &&
      (hardware_bridge_->kiosk_enabled() || hardware_bridge_->payment_active()) &&
      (message == WM_CLOSE ||
       (message == WM_SYSCOMMAND && (wparam & 0xFFF0) == SC_CLOSE))) return 0;
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
