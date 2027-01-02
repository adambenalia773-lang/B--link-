#pragma once
// B-Link native side for Windows: screen capture (DXGI Desktop Duplication),
// H.264 encode/decode (Media Foundation), mouse injection (SendInput) and a
// Flutter texture for the decoded picture. Same channel API as Android.

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <flutter/flutter_engine.h>

#define WM_BLINK_PUMP (WM_APP + 77)

class BlinkNative {
 public:
  // Call once after the Flutter engine exists (FlutterWindow::OnCreate).
  static void Install(flutter::FlutterEngine* engine, HWND hwnd);
  // Call from the window procedure when WM_BLINK_PUMP arrives (platform thread).
  static void PumpStatic();
};
