"""VS x64：在真实 Win32 窗口上编译并执行实际 ResolveResizeHit。

WM_NCCALCSIZE 接线由 window_caption_snap_test.py 的源码契约覆盖；
这里只保留真实边框命中这一独立运行时价值，不再抽取整个 MessageHandler。
"""

import argparse
from pathlib import Path
import subprocess
import sys


def block(source, marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    out = (args.out or root / "tmp/window-caption-test").resolve()
    out.mkdir(parents=True, exist_ok=True)
    source = (root / "windows/runner/flutter_window.cpp").read_text(encoding="utf-8")
    resolve = block(source, "LRESULT FlutterWindow::ResolveResizeHit(POINT screen_point)")
    resolve = resolve.replace("LRESULT FlutterWindow::", "LRESULT ", 1)
    harness = r'''
#include <windows.h>
#include <iostream>
#include "caption_snap.h"
class Probe {
 public:
  explicit Probe(HWND hwnd) : hwnd_(hwnd) {}
  HWND GetHandle() { return hwnd_; }
{{RESOLVE}}
 private:
  HWND hwnd_;
  bool fullscreen_ = false;
  RECT caption_max_rect_{};
};
int main() {
  SetProcessDPIAware();
  WNDCLASSW cls{}; cls.lpfnWndProc=DefWindowProcW; cls.hInstance=GetModuleHandleW(nullptr);
  cls.lpszClassName=L"MD3MusicCaptionRegression";
  if (!RegisterClassW(&cls)) return 3;
  HWND hwnd=CreateWindowExW(0,cls.lpszClassName,L"MD3Music caption probe",
      WS_OVERLAPPEDWINDOW,100,100,900,600,nullptr,nullptr,cls.hInstance,nullptr);
  if (!hwnd) return 4;
  Probe probe(hwnd);
  int failures=0;
  RECT bounds{}; GetWindowRect(hwnd,&bounds);
  const int expected[]={HTLEFT,HTRIGHT,HTTOP,HTBOTTOM,HTCLIENT};
  const POINT points[]={{bounds.left+1,bounds.top+100},{bounds.right-2,bounds.top+100},
      {bounds.left+100,bounds.top+1},{bounds.left+100,bounds.bottom-2},
      {bounds.right-30,bounds.top+16}};
  const char* names[]={"resize-left","resize-right","resize-top","resize-bottom","flutter-caption-buttons"};
  for (int i=0;i<5;++i) {
    const auto hit=probe.ResolveResizeHit(points[i]);
    const bool passed=hit==expected[i];
    std::cout<<names[i]<<": hit="<<hit<<" expected="<<expected[i]<<" "<<(passed?"PASS":"FAIL")<<"\n";
    if (!passed) ++failures;
  }
  DestroyWindow(hwnd); UnregisterClassW(cls.lpszClassName,cls.hInstance);
  return failures?1:0;
}
'''.replace("{{RESOLVE}}", resolve)
    cpp = out / "window_caption_test.cpp"
    cpp.write_text(harness, encoding="utf-8")
    exe = out / "window_caption_test.exe"
    result = subprocess.run(["cl", "/nologo", "/std:c++17", "/EHsc", "/utf-8", "/W4", "/WX", "/wd4100", "/DUNICODE", "/D_UNICODE", f"/I{root / 'windows/runner'}", str(cpp), f"/Fo{out / 'window_caption_test.obj'}", f"/Fe{exe}", "user32.lib", "dwmapi.lib"], cwd=out)
    if result.returncode:
        return result.returncode
    return subprocess.run([str(exe)], cwd=out).returncode


if __name__ == "__main__":
    sys.exit(main())
