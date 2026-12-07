// 原生启动探针：把窗口生命周期关键节点写入
// %APPDATA%\com.md3music\md3Music\diagnostic_logs\native_startup.log，
// 用于定位「窗口创建 → cloak → 首帧提交 → uncloak」各阶段耗时（见
// docs/2026-11-27-windows-startup-glass-regression.md 第九节）。
// 约定：_wfsopen + _SH_DENYNO（应用运行中可读）、QueryPerformanceCounter
// 计时、逐行 fflush、任何失败静默降级——探针绝不能影响启动。
#pragma once

#include <windows.h>
#include <cstdio>
#include <string>

namespace native_startup_probe {

inline void Log(const char* phase, const char* detail = nullptr) {
  static LARGE_INTEGER freq = {};
  static LARGE_INTEGER anchor = {};
  static bool anchored = false;
  if (!anchored) {
    anchored = true;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&anchor);
  }
  LARGE_INTEGER now = {};
  QueryPerformanceCounter(&now);
  const double ms =
      static_cast<double>(now.QuadPart - anchor.QuadPart) * 1000.0 /
      static_cast<double>(freq.QuadPart > 0 ? freq.QuadPart : 1);

  wchar_t appdata[MAX_PATH] = {};
  const DWORD n = GetEnvironmentVariableW(L"APPDATA", appdata, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return;
  const std::wstring dir = std::wstring(appdata) +
                           L"\\com.md3music\\md3Music\\diagnostic_logs";
  CreateDirectoryW((dir + L"\\..").c_str(), nullptr);
  CreateDirectoryW(dir.c_str(), nullptr);

  FILE* f = _wfsopen((dir + L"\\native_startup.log").c_str(), L"a", _SH_DENYNO);
  if (f == nullptr) return;
  SYSTEMTIME st = {};
  GetLocalTime(&st);
  const char* d = detail != nullptr ? detail : "";
  fprintf(f,
          "%04d-%02d-%02d %02d:%02d:%02d.%03d [NATIVE] phase=%s "
          "elapsed_ms=%.1f detail=%s\n",
          st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
          st.wMilliseconds, phase, ms, d);
  fflush(f);
  fclose(f);
}

}  // namespace native_startup_probe
