#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <optional>
#include <variant>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

// Reads an int that Dart may send as 32 or 64 bits.
int ReadInt(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return 0;
  if (auto v = std::get_if<int32_t>(&it->second)) return *v;
  if (auto v = std::get_if<int64_t>(&it->second)) return static_cast<int>(*v);
  return 0;
}

const std::vector<uint8_t>* ReadBytes(const flutter::EncodableMap& map,
                                      const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return nullptr;
  return std::get_if<std::vector<uint8_t>>(&it->second);
}

// Builds a 32-bit alpha icon from straight (non premultiplied) RGBA pixels.
HICON IconFromRgba(const std::vector<uint8_t>* rgba, int size) {
  if (!rgba || size <= 0 || size > 512 ||
      rgba->size() < static_cast<size_t>(size) * size * 4) {
    return nullptr;
  }
  BITMAPV5HEADER header = {};
  header.bV5Size = sizeof(header);
  header.bV5Width = size;
  header.bV5Height = -size;  // top-down rows, like the Dart image
  header.bV5Planes = 1;
  header.bV5BitCount = 32;
  header.bV5Compression = BI_BITFIELDS;
  header.bV5RedMask = 0x00FF0000;
  header.bV5GreenMask = 0x0000FF00;
  header.bV5BlueMask = 0x000000FF;
  header.bV5AlphaMask = 0xFF000000;

  void* bits = nullptr;
  HDC dc = GetDC(nullptr);
  HBITMAP color =
      CreateDIBSection(dc, reinterpret_cast<BITMAPINFO*>(&header),
                       DIB_RGB_COLORS, &bits, nullptr, 0);
  ReleaseDC(nullptr, dc);
  if (!color || !bits) {
    if (color) DeleteObject(color);
    return nullptr;
  }
  auto* dst = static_cast<uint8_t*>(bits);
  const uint8_t* src = rgba->data();
  const size_t pixels = static_cast<size_t>(size) * size;
  for (size_t i = 0; i < pixels; ++i) {
    dst[i * 4 + 0] = src[i * 4 + 2];  // B
    dst[i * 4 + 1] = src[i * 4 + 1];  // G
    dst[i * 4 + 2] = src[i * 4 + 0];  // R
    dst[i * 4 + 3] = src[i * 4 + 3];  // A
  }
  // The mask is ignored for alpha icons but must exist (rows are WORD
  // aligned).
  std::vector<uint8_t> mask_bits(((size + 15) / 16) * 2 * size, 0);
  HBITMAP mask = CreateBitmap(size, size, 1, 1, mask_bits.data());

  ICONINFO info = {};
  info.fIcon = TRUE;
  info.hbmMask = mask;
  info.hbmColor = color;
  HICON icon = CreateIconIndirect(&info);
  DeleteObject(color);
  if (mask) DeleteObject(mask);
  return icon;
}

}  // namespace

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

  taskbar_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "sonda/taskbar",
          &flutter::StandardMethodCodec::GetInstance());
  taskbar_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleTaskbarCall(call, std::move(result));
      });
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
  taskbar_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  if (big_icon_) DestroyIcon(big_icon_);
  if (small_icon_) DestroyIcon(small_icon_);
  big_icon_ = small_icon_ = nullptr;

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
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

void FlutterWindow::ApplyIcons(HICON large, HICON little, bool owned) {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  SendMessage(hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(large));
  SendMessage(hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(little));
  // The window no longer uses the old ones: free them.
  if (big_icon_ && big_icon_ != large) DestroyIcon(big_icon_);
  if (small_icon_ && small_icon_ != little) DestroyIcon(small_icon_);
  big_icon_ = owned ? large : nullptr;
  small_icon_ = owned ? little : nullptr;
}

void FlutterWindow::HandleTaskbarCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND hwnd = GetHandle();
  const std::string& method = call.method_name();
  if (method == "iconSizes") {
    const UINT dpi = hwnd ? FlutterDesktopGetDpiForHWND(hwnd) : 96;
    flutter::EncodableMap sizes;
    sizes[flutter::EncodableValue("big")] =
        flutter::EncodableValue(MulDiv(32, dpi, 96));
    sizes[flutter::EncodableValue("small")] =
        flutter::EncodableValue(MulDiv(16, dpi, 96));
    result->Success(flutter::EncodableValue(sizes));
  } else if (method == "setIcon") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Error("bad_args", "Expected a map");
      return;
    }
    HICON large =
        IconFromRgba(ReadBytes(*args, "big"), ReadInt(*args, "bigSize"));
    HICON little =
        IconFromRgba(ReadBytes(*args, "small"), ReadInt(*args, "smallSize"));
    if (!large || !little) {
      if (large) DestroyIcon(large);
      if (little) DestroyIcon(little);
      result->Error("icon", "Could not create the icon");
      return;
    }
    ApplyIcons(large, little, true);
    result->Success();
  } else if (method == "reset") {
    HINSTANCE instance = GetModuleHandle(nullptr);
    const UINT dpi = hwnd ? FlutterDesktopGetDpiForHWND(hwnd) : 96;
    auto large = static_cast<HICON>(LoadImage(
        instance, MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
        MulDiv(32, dpi, 96), MulDiv(32, dpi, 96), LR_DEFAULTCOLOR | LR_SHARED));
    auto little = static_cast<HICON>(LoadImage(
        instance, MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
        MulDiv(16, dpi, 96), MulDiv(16, dpi, 96), LR_DEFAULTCOLOR | LR_SHARED));
    ApplyIcons(large, little, false);
    result->Success();
  } else {
    result->NotImplemented();
  }
}
