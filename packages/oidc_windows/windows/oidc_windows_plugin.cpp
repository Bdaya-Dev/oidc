#include "include/oidc_windows/oidc_windows.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <map>
#include <memory>

namespace {

using flutter::EncodableValue;

// Shows |window| in front of the other windows and gives it the focus, if
// Windows allows that.
void BringToFront(HWND window) {
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  } else if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  if (::SetForegroundWindow(window)) {
    return;
  }

  // Windows gives the focus only to the app the user is working in, and that is
  // still the browser. Attaching to the browser's input queue
  // (AttachThreadInput) would get the focus anyway, but then this app hangs
  // whenever the browser does:
  // https://devblogs.microsoft.com/oldnewthing/20130607-00/?p=4143
  //
  // So leave the focus where it is, try to put the window above the others and
  // flash its taskbar button. Windows may refuse the first; then the button is
  // what the user sees. A window that is always on top already is above the
  // others, and would lose that setting here.
  if (!(::GetWindowLongPtr(window, GWL_EXSTYLE) & WS_EX_TOPMOST)) {
    const UINT flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
    ::SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, flags);
    ::SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0, flags);
  }
  FLASHWINFO flash = {};
  flash.cbSize = sizeof(flash);
  flash.hwnd = window;
  flash.dwFlags = FLASHW_TRAY;
  flash.uCount = 3;
  ::FlashWindowEx(&flash);
}

class OidcWindows : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows *registrar);

  explicit OidcWindows(flutter::PluginRegistrarWindows *registrar);

  virtual ~OidcWindows();

 private:
  // Called when a method is called on this plugin's channel from Dart.
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // The app's window, or null if this engine runs without one.
  HWND GetAppWindow() const;

  // Owns this plugin, so it outlives it.
  flutter::PluginRegistrarWindows *registrar_;
};

// static
void OidcWindows::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows *registrar) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          registrar->messenger(), "com.bdayadev.oidc/windows",
          &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<OidcWindows>(registrar);

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto &call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

OidcWindows::OidcWindows(flutter::PluginRegistrarWindows *registrar)
    : registrar_(registrar) {}

OidcWindows::~OidcWindows() {}

HWND OidcWindows::GetAppWindow() const {
  flutter::FlutterView *view = registrar_->GetView();
  if (!view) {
    return nullptr;
  }
  // The Flutter view is a child of the app's window.
  return ::GetAncestor(view->GetNativeWindow(), GA_ROOT);
}

void OidcWindows::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue> &method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  // Answers whether there is a window, not whether Windows gave it the focus.
  if (method_call.method_name().compare("bringAppToFront") == 0) {
    HWND window = GetAppWindow();
    if (window) {
      BringToFront(window);
    }
    result->Success(EncodableValue(window != nullptr));
  }
  else {
    result->NotImplemented();
  }
}

}  // namespace

void OidcWindowsRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  OidcWindows::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
