#include "flutter_window.h"

#include <optional>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include "flutter/generated_plugin_registrant.h"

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
  flutter::MethodChannel<flutter::EncodableValue> relay(
      flutter_controller_->engine()->messenger(), "localrelay/actions",
      &flutter::StandardMethodCodec::GetInstance());
  relay.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "availableBytes" && call.arguments()) {
      const auto* path = std::get_if<std::string>(call.arguments());
      if (path) {
        int size = MultiByteToWideChar(CP_UTF8, 0, path->c_str(), -1, nullptr, 0);
        std::wstring folder(size, 0);
        ULARGE_INTEGER free_bytes{};
        if (size > 0 && MultiByteToWideChar(CP_UTF8, 0, path->c_str(), -1, folder.data(), size) &&
            GetDiskFreeSpaceExW(folder.c_str(), &free_bytes, nullptr, nullptr)) {
          result->Success(flutter::EncodableValue(static_cast<int64_t>(free_bytes.QuadPart)));
          return;
        }
      }
      result->Success();
      return;
    }
    if (call.method_name() != "relayResult" || !call.arguments()) {
      result->NotImplemented();
      return;
    }
    const auto* message = std::get_if<std::string>(call.arguments());
    if (!message) {
      result->Error("invalid", "Missing notification message");
      return;
    }
    NOTIFYICONDATAW data{};
    data.cbSize = sizeof(data);
    data.hWnd = GetHandle();
    data.uID = 42;
    data.uFlags = NIF_INFO | NIF_ICON;
    data.hIcon = LoadIcon(nullptr, IDI_INFORMATION);
    data.dwInfoFlags = NIIF_INFO;
    wcscpy_s(data.szInfoTitle, L"LocalRelay");
    int size = MultiByteToWideChar(CP_UTF8, 0, message->c_str(), -1, nullptr, 0);
    if (size > 0) {
      std::wstring text(size, 0);
      MultiByteToWideChar(CP_UTF8, 0, message->c_str(), -1, text.data(), size);
      wcsncpy_s(data.szInfo, text.c_str(), _TRUNCATE);
    }
    if (!Shell_NotifyIconW(NIM_MODIFY, &data)) Shell_NotifyIconW(NIM_ADD, &data);
    SetTimer(data.hWnd, 4242, 12000, nullptr);
    result->Success();
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
    case WM_TIMER:
      if (wparam == 4242) {
        KillTimer(hwnd, 4242);
        NOTIFYICONDATAW data{};
        data.cbSize = sizeof(data);
        data.hWnd = hwnd;
        data.uID = 42;
        Shell_NotifyIconW(NIM_DELETE, &data);
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
