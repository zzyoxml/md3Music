# Linux 桌面版（x86_64）

Linux 桌面版基于 Flutter GTK runner，复用现有 Dart UI 代码，通过 `media_kit`（libmpv）提供音频与视频后端，并接入 MPRIS2 系统媒体控制与 AppIndicator 系统托盘。

## 构建

依赖：

- Flutter 3.47.0+（已验证 3.50.1 / Dart 3.14.0）
- Rust stable（`cargo`；CMake 会自动构建 `kugou_api_server/rust` 并打包 `lib/libkugou_server.so`）
- clang、CMake、Ninja、pkg-config、GTK3 开发包（`gtk+-3.0`）
- `patchelf`（用于打包前修正插件 RUNPATH）
- 运行时需要 `mpv` / `libmpv.so.2`；系统托盘可选，需要 `libayatana-appindicator3.so.1`

Arch / CachyOS 示例：

```bash
sudo pacman -S --needed clang cmake ninja pkgconf gtk3 mpv libayatana-appindicator patchelf
```

构建：

```bash
flutter pub get
flutter build linux --release
bash linux/fix_bundle_runtime.sh
```

构建产物位于 `build/linux/x64/release/bundle/`：

- `md3music`：主程序
- `lib/libkugou_server.so`：CMake 自动从源码构建的内嵌 Rust API 服务器
- `data/md3music.png`：复用 `web/icons/Icon-512.png` 的应用图标
- `install-desktop-entry.sh`：可选，将应用注册到当前用户的 `~/.local/share/applications`

## 本次移植的主要改动

- 新增 `linux/` Flutter GTK runner（应用 ID `com.md3music.md3music`，默认窗口 1280×800，最小 960×640）。
- 新增 `lib/core/platform_capabilities.dart` 的 `isLinuxDesktop` / `isPcDesktop`，将桌面双侧栏、键鼠/滚轮/右键交互、桌面设置等平台门控从 Windows 扩展到 Linux；Windows 专属能力（更新、任务栏进度、WASAPI/Viper 等）在 Linux 隐藏或降级。
- 音频：`just_audio_media_kit` + `media_kit_libs_linux`，在 `main.dart` 仅对 Linux 启用。
- 视频：`video_player_media_kit`，统一走 libmpv。
- 内嵌 Rust API 服务器：`kugou_api_server/rust` 新增 `tls_roots.rs`，以 `webpki-roots` 为底，非 Android 平台支持通过 `SSL_CERT_FILE` 追加系统/代理 CA；修复在线接口 `UnknownIssuer`。
- 安全存储：新增 `lib/core/services/secure_store.dart`。Linux 写入 `~/.local/share/com.md3music.md3music/secure_store.json`（权限 0600，明文存储，非 keystore 级加密）；Android/iOS/Windows 保持原有 `FlutterSecureStorage`。
- 系统媒体控制：新增 `lib/core/services/mpris_service.dart`，注册 `org.mpris.MediaPlayer2.md3music`。
- 系统托盘：`linux/runner/my_application.cc` 动态加载 `libayatana-appindicator3.so.1`，托盘菜单支持显示主窗口、播放/暂停、上一首、下一首、退出；托盘可用时关闭窗口改为隐藏到托盘。
- 修复 Flutter embedder `delete-event` 处理器先于应用连接导致关闭即退出的问题：在 `fl_view` realize 之前连接 `main_window_delete_event`。
- `linux/fix_bundle_runtime.sh`：将插件 RUNPATH 改为 `$ORIGIN`，并在 bundle 内创建 `libmpv.so.1 -> /usr/lib/libmpv.so.2` 兼容链接，兼容 CachyOS/Arch 的 libmpv 0.42。
- 修复 Linux 播放崩溃：`libflutter_linux_gtk.so` 导出了无版本号的 `_Unwind_*` 符号，而系统 libmpv 使用的 LuaJIT 导入版本化的 `_Unwind_RaiseException@GCC_3.0`。原可执行文件的 `DT_NEEDED` 中 Flutter 排在系统 `libgcc_s.so.1` 之前，导致 LuaJIT 的异常展开错误绑定到 Flutter 私有实现，mpv 加载 Lua 脚本（`console.lua`）并抛错时触发 SIGSEGV。`linux/runner/CMakeLists.txt` 通过临时 `--no-as-needed` 提前链接 `libgcc_s`（`DT_NEEDED` 第 1 项，位于 Flutter 之前），使动态加载器优先解析到系统符号。

## 已验证范围（2026-12-24，x86_64）

- 构建：`flutter build linux --release` 通过；`flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings` 退出码 0（仅 info 级提示）。
- 真实桌面（CachyOS，KDE Plasma 6 Wayland + XWayland）：启动到主界面、登录态资料加载、发现页/搜索真实在线数据、本地扫描与播放（ALSA null 设备）、MPRIS2 属性/控制、AppIndicator 托盘注册、关闭到托盘、托盘退出均验证通过。
- 在线播放与崩溃回归（CachyOS，mpv 0.42 / LuaJIT 2.1）：修复前通过 MPRIS `PlayPause` 恢复在线歌曲后约 6 秒内 SIGSEGV，崩溃线程为 mpv 的 `lua/console`；修复后 `LD_DEBUG=bindings` 确认 `libluajit-5.1.so.2` 的 `_Unwind_RaiseException [GCC_3.0]` 绑定到 `/usr/lib/libgcc_s.so.1`，在线歌曲持续播放约 27 秒并连续切歌两次均无新 coredump。
- 边界：仅 x86_64；MV 出帧、界面内歌词出帧未自动化验证；桌面歌词浮窗未实现；托盘“显示主窗口”菜单项未实际点击验证。

## 已知限制

- Linux 专属桌面歌词浮窗未实现；应用内歌词显示与偏好设置可用。
- Windows / Android 专属能力在 Linux 不可用或安全降级：系统更新、任务栏进度、WASAPI 环回频谱、系统音效/Viper/ASIO、USB 独占与 32-bit 输出、系统声音内录识别、全局热键、通知栏/锁屏歌词、桌面小组件、扫码登录等。
- `secure_store.json` 为 0600 明文，仅适用于可信本地账户。
- 构建产物依赖 glibc ≥ 2.35；更老的发行版需要自行从源码重编。