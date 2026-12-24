# MD3Music

<div align="center">
<img src="assets/images/app_icon.webp" width="128" alt="MD3Music 应用图标" />

<p><strong>A modern Material 3 music player built with Flutter &amp; Rust.</strong><br />
支持 Android、Windows、Linux 与 Android TV，提供 Material 3 / Apple Music 风格的播放体验。</p>

[![Flutter](https://img.shields.io/badge/Flutter-3.47.0+-02569B?logo=flutter)](https://flutter.dev) [![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20Windows%20%7C%20Linux%20%7C%20TV-green)](https://github.com/zzyoxml/md3Music/releases) [![License](https://img.shields.io/badge/License-AGPL--3.0-blue)](LICENSE)

<p>
  <a href="https://md3music.ccwu.cc">官网</a> ·
  <a href="https://github.com/zzyoxml/md3Music/releases">下载最新版</a> ·
  <a href="#-功能特性">功能特性</a> ·
  <a href="#-快速开始">构建指南</a> ·
  <a href="MCP_GUIDE.md">AI 代理接入</a> ·
  <a href="CONTRIBUTING.md">贡献指南</a> ·
</p>

</div>

<p align="center">
  <img src="img/phone/md3/Screenshot_2026-08-31-23-35-42-974_com.md3music.md3music-edit.png" width="220" alt="MD3Music Material 3 播放页" />
  <img src="img/phone/md3/Screenshot_2026-08-31-23-35-52-228_com.md3music.md3music-edit.png" width="220" alt="MD3Music Material 3 发现页" />
  <img src="img/phone/md3/Screenshot_2026-08-31-23-36-24-517_com.md3music.md3music-edit.png" width="220" alt="MD3Music Material 3 歌词页" />
</p>

MD3Music 是一款基于酷狗音乐 API 的 Flutter 音乐播放器，内置嵌入式 Rust API 服务器，无需外部服务器即可使用。支持手机/平板、Windows 桌面、Linux 桌面（x86_64）、车机与 Android TV，提供 MD3 与 Apple Music 风格播放页、逐字歌词和多种音频输出能力。本项目仅供学习，请勿用于商业用途，详情见[免责声明](DISCLAIMER.md)。

> **版本说明**：V5 之前的所有版本与分支均已废弃并彻底删除，请勿使用过时版本。最新版请前往 [GitHub Releases](https://github.com/zzyoxml/md3Music/releases)。
>
> 公开仓库代码由私有开发仓按白名单导出并覆盖同步；直接提交到公开仓的改动可能被下次同步覆盖。
>
> **投屏功能声明**：投屏采用行业标准的通用传输协议（DLNA/AirPlay），仅用于在个人家庭网络内将音乐流转至用户本人合法拥有的播放设备，不涉及对音乐文件的再存储、分发或向公众传播。
>
> **关于下载与分享**：本项目软件不提供任何方式的歌曲下载 ，不提供歌曲外链分享 ，app运行在内嵌服务器，非云服务我们项目不保存任何用户数据 ，所有数据均只存在用户自己设备上，我们不收集来自用户的任何数据，项目仅供学习。 
>
> 请勿用于公共场所播放或多人同步观看场景，以及随意魔改收费，否则由此引发的一切法律责任由使用者/修改者 自行承担。

***
## 🏆 Trendshift Achievements

<p align="center">
  <a href="https://trendshift.io/repositories/123225"><img src="https://trendshift.io/api/badge/repositories/123225" alt="Featured on GitHub Trending" /></a>
  <a href="https://trendshift.io/repositories/123225"><img src="https://trendshift.io/api/badge/trendshift/repositories/123225/daily?language=Dart" alt="#2 Dart Repository Of The Day on Trendshift" /></a>
</p>
<p align="center">
  <a href="https://trendshift.io/repositories/123225"><img src="https://trendshift.io/api/badge/trendshift/repositories/123225/weekly?language=Dart" alt="#5 Dart Repository Of The Week on Trendshift" /></a>
  <a href="https://trendshift.io/repositories/123225?utm_source=trendshift-badge&utm_medium=badge&utm_campaign=badge-trendshift-123225" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/123225/monthly?language=Dart" alt="zzyoxml%2Fmd3Music | Trendshift" width="250" height="55"/></a>
</p>

## 📈 GitHub Star 趋势

<p align="center">
  <a href="https://kaiyuanbang.cn/zh-cn/repo/zzyoxml-md3music.html">
    <img src="assets/star-trend.svg" alt="MD3Music 最近 90 天 GitHub Star 趋势" />
  </a>
</p>

> README 中展示的是静态趋势预览。点击图表打开开源榜交互页面后，可将鼠标悬停在曲线上查看对应日期、Stars 和单日增长。数据由 GitHub Actions 定时读取 GitHub API，并保存为仓库内的每日历史快照。

***

## ✨ 功能特性

- **在线音乐** — 搜索、每日推荐、排行榜、新碟上架、听歌识曲、私人 FM、歌单/专辑/歌手/评论/MV、云盘、听书、场景音乐、频道、刷刷短视频、一起听、刷歌推荐
- **本地音乐** — 文件夹浏览、内嵌封面与歌词、本地收藏、音质标签、多维度排序、在线歌曲元数据智能匹配；Android 支持扫描系统授权目录中的 U 盘等外部存储音乐
- **播放体验** — 多音质选择（标准/高质/无损/Hi-Res）、USB 独占输出、均衡器、AutoMix 无缝过渡、响度均衡、DLNA 投屏、睡眠定时、倍速、进度记忆、画中画
- **视觉效果** — 动态封面、3D 景深封面（全功能版）、流动背景，歌曲/MV 弹幕支持透明度、速度与颜色设置
- **歌词显示** — Apple Music 风格逐字歌词（KRC/LRC），支持翻译/罗马音、辉光、模糊、动态取色，以及桌面/锁屏/蓝牙歌词与 lyricinfo lyricon词幕 SuperLyric flyme歌词 推送协议
- **用户中心** — VIP 三签到、多账号管理、听歌等级/排行/识曲、收藏与播放历史、桌面小组件
- **个性化** — MD3E/AM 双风格、配色算法与主题色/动态取色、深色模式、自定义壁纸与字体；Android 提供四套桌面图标（含 Android 13+ 主题图标单色层），全局文字及两种播放页歌词颜色可独立设置
- **界面布局** — 液态玻璃 UI（Beta）及标准/极致/自定义外观，支持双栏开关、悬浮迷你播放器、主页 Tab 管理与侧边栏宽度调节；手机横屏使用紧凑导航栏，宽度可按平台在默认值附近调整
- **设置管理** — 设置项搜索、Android 分组震动反馈、Flyme 状态栏歌词字号调节、一键还原默认设置并保留登录状态
- **Windows 桌面** — 便携版、系统托盘、SMTC 系统媒体控制、桌面歌词、单实例启动、全屏/沉浸式播放页，以及版本检查与便携版更新；提供增量构建的极速便携包入口
- **Linux 桌面** — Flutter GTK runner、`media_kit`（libmpv）音频/视频后端、MPRIS2 系统媒体控制、AppIndicator 系统托盘与关闭到托盘；支持在线与本地音乐，详见 [linux/README.md](linux/README.md)
- **车机模式** — 自适应播放面板、左右停靠与底部 dock 避让；支持小米 CarWith / Jovi InCar 歌词显示及跟随车机深浅色
- **电视端** — 遥控器焦点导航、播放/歌词/评论交互及播放队列操作
- **AI 代理** — 内置 [MCP 接入](MCP_GUIDE.md)，支持搜索、播放控制与歌词查询，提供只读模式及写操作确认；默认关闭，支持 HTTP / stdio 桥接

***

## 🏗️ 架构说明

### 本地架构

```
┌────────────────────────────────────────────────────────────────┐
│                       MD3Music App                             │
│   ┌───────────────────────┐      ┌─────────────────────────┐   │
│   │    Flutter UI (Dart)  │      │  嵌入式 Rust API 服务器  │   │
│   │                       │      │     (127.0.0.1)         │   │
│   └───────────┬───────────┘      └───────────┬─────────────┘   │
│               │              JNI / FFI       │                 │
│               └─────────────────┬────────────┘                 │
│                                 ▼                              │
│              ┌──────────────────────────────────┐              │
│              │         本地数据 / 缓存           │              │
│              └──────────────────────────────────┘              │
└────────────────────────────────────────────────────────────────┘
```

### 核心特点

- **嵌入式 Rust 服务器** — App 启动时通过 `libkugou_server.so`（JNI/MethodChannel）启动本地 tiny\_http 服务器（`127.0.0.1`），所有酷狗 API 请求在本地处理
- **高性能低资源** — Rust 实现取代旧 Node.js 方案，内存占用更低，启动更快
- **无需外部服务器** — 用户无需自行搭建 API 服务器
- **多架构支持** — 当前本地打包覆盖 armeabi-v7a、arm64-v8a 与 x86\_64；正式发布提供标准版 arm64-v8a（Impeller）与 armeabi-v7a（Skia）、TV 版 armeabi-v7a（32 位 Skia），x86 仅保留历史原生库，不在常规发布范围内
- **本地投屏支持** — 内置局域网 HTTP 服务器（支持 Range 请求），本地音乐也能投屏到 DLNA 设备

***

## 🔄 CI/CD

项目配置了 GitHub Actions，推送 `v*` 标签会自动构建并创建 GitHub Release。当前正式发布包含 **4 个 APK、1 个 Windows 便携版 ZIP**，另附仅供开发者还原崩溃堆栈的 symbols 符号包：

- `MD3Music-<版本>-standard-arm64-v8a.apk`：标准版 · Impeller（推荐）
- `MD3Music-<版本>-armeabi-v7a.apk`：标准版 · Skia（老设备）
- `MD3Music-<版本>-apple-music-arm64-v8a.apk`：随身听兼容版 · Vivo 原子随身听 · Impeller（包名 `com.apple.android.music`，不含 3D 封面）
- `MD3Music-<版本>-tv-armeabi-v7a.apk`：TV 版 · Android TV 32 位 · Skia（适用于老旧电视盒子）
- `md3music-windows-<版本>.zip`：Windows 便携版 · 解压后运行 `md3music.exe`，自带 VC++ 运行库
- `MD3Music-<版本>-symbols.zip`：对应 APK 的 Flutter 混淆符号表，普通用户无需下载

截至本次更新，[最新 Release](https://github.com/zzyoxml/md3Music/releases/latest) 为 **v6.4.1**，可下载上述安装包；后续版本以 Release 页面为准。各版本详细变更见 [CHANGELOG.md](CHANGELOG.md)。

注意：私有开发仓的一键入口 `scripts/md3.ps1` 不随公开树导出；公开树保留 `scripts/tasks/android.ps1`、`scripts/tasks/windows.ps1` 和 `scripts/tools/mcp_stdio_bridge.py`。

***

## 📷 更多界面预览

### 手机 · Apple Music 风格

<p align="center">
  <img src="img/phone/applemusic/Screenshot_2026-08-31-23-22-42-956_com.md3music.md3music-edit.png" width="220" alt="手机 Apple Music 风格 1" />
  <img src="img/phone/applemusic/Screenshot_2026-08-31-23-26-45-407_com.md3music.md3music-edit.png" width="220" alt="手机 Apple Music 风格 2" />
  <img src="img/phone/applemusic/Screenshot_2026-08-31-23-27-17-235_com.md3music.md3music-edit.png" width="220" alt="手机 Apple Music 风格 3" />
</p>

### 手机 · 更多界面(夜间和横屏)

<p align="center">
  <img src="img/phone/other/Screenshot_2026-08-31-23-47-10-817_com.md3music.md3music-edit.png" width="220" alt="手机更多界面 1" />
  <img src="img/phone/other/Screenshot_2026-08-31-23-45-14-931_com.md3music.md3music-edit.png" width="220" alt="手机更多界面 2" />
  <img src="img/phone/other/Screenshot_2026-08-31-23-45-31-324_com.md3music.md3music-edit.png" width="220" alt="手机更多界面 3" />
</p>


<p align="center">
  <img src="img/phone/other/Screenshot_2026-08-31-23-44-24-306_com.md3music.md3music.jpg" width="600" alt="手机更多界面 4" />
</p>

### 平板 · Material Design 3

<p align="center">
  <img src="img/pad/md3/mmexport1788192053922.jpg" width="600" alt="平板 MD3 界面 1" />
  <img src="img/pad/md3/mmexport1788192055275.jpg" width="600" alt="平板 MD3 界面 2" />
</p>

### 平板 · Apple Music 风格(横屏 和 zen沉浸模式)

<p align="center">
  <img src="img/pad/applemusic/mmexport1788192056938.jpg" width="600" alt="平板 Apple Music 风格 1" />
  <img src="img/pad/applemusic/mmexport1788192058255.jpg" width="600" alt="平板 Apple Music 风格 2" />
</p>

### Flyme 状态栏歌词

<p align="center">
  <img src="img/phone/flyme/lyric.gif" width="260" alt="状态栏歌词实际效果" />
  <img src="img/phone/flyme/settings.png" width="260" alt="状态栏歌词设置" />
</p>

## 🚀 快速开始

### 前置要求

- **Flutter SDK** 3.47.0 或更高版本（仓库当前环境为 3.50.1）
- **Dart SDK** 3.12.0 或更高版本（仓库当前环境为 3.14.0）
- **Rust** stable（用于构建嵌入式 API 服务器，若使用已提交的 `.so` 可跳过；Windows 桌面构建要求 cargo ≥ 1.85）
- **Android Studio** / VS Code
- **Android NDK** 28.2.13676358（用于 Rust 交叉编译）
- **JDK 17**（Android Gradle 构建使用）
- **Linux 桌面构建额外依赖**（仅构建 Linux 版时需要）：clang、CMake、Ninja、pkg-config、GTK3 开发包、libmpv 与 `patchelf`（打包修正 RUNPATH）

已验证构建环境：Flutter 3.50.1、Dart 3.14.0、Android NDK 28.2.13676358。Android `compileSdk = 36`、`targetSdk = 35`。

### 1. 克隆项目

```bash
git clone https://github.com/zzyoxml/md3Music.git
cd md3Music
```

### 2. 安装 Flutter 依赖

```bash
flutter pub get
```

### 3. 构建 Rust 服务器（可选）

`libkugou_server.so` 已提交进 Git 仓库，通常无需重新编译。仅当你修改了 `kugou_api_server/rust/src/` 下的代码时才需要重建：

```bash
# 主机编译验证
cd kugou_api_server/rust
cargo build --release

# 安卓交叉编译（4 个 ABI，需要 NDK）
./build_android.sh
```

### 4. 运行应用（调试模式）

```bash
# 连接 Android 设备后执行
flutter run
```

### 5. 构建发布版 APK

公开仓库没有上游仓库的一键入口 `scripts/md3.ps1`。在 Windows PowerShell 中直接运行公开树提供的独立构建脚本：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\tasks\android.ps1
```

该脚本默认构建标准版（arm64-v8a、armeabi-v7a、x86_64）及随身听兼容版（arm64-v8a），共 4 个本地 APK，输出到 `build\app\outputs\flutter-apk\`；默认不构建 3D 封面和端侧分离版本。

正式发布 CI 固定提供 4 个 Android APK（标准版 64 位 Impeller、标准版 32 位 Skia、随身听兼容版 64 位、TV 版 32 位 Skia）和 1 个 Windows ZIP，共 5 个下载文件，文件名保持本页「下载」列表中的格式。请前往 [GitHub Releases](https://github.com/zzyoxml/md3Music/releases/latest) 获取正式发布版本。

> 标准版发布文件名分别为 `MD3Music-<版本>-standard-arm64-v8a.apk` 与 `MD3Music-<版本>-armeabi-v7a.apk`。全功能版仅保留手动构建能力，不进入 CI 默认构建和正式发布产物。

> 公开仓库仅包含 `scripts/tasks/android.ps1`、`scripts/tasks/windows.ps1`、`scripts/tools/mcp_stdio_bridge.py` 三个脚本文件；构建 Windows 便携版请使用 `scripts/tasks/windows.ps1`，而不是上游仓库的 `scripts/md3.ps1`。

### 6. 构建 Linux 桌面版（x86_64）

Linux 桌面版使用 Flutter GTK runner，构建时由 CMake 自动调用 `cargo build --release` 编译内嵌 Rust API 服务器，不需要预先提交二进制文件。前置依赖见 [linux/README.md](linux/README.md)（clang、CMake、Ninja、pkg-config、GTK3 开发包、mpv/libmpv 与 Rust stable）。

```bash
flutter pub get
flutter build linux --release
bash linux/fix_bundle_runtime.sh   # 打包前必需：插件 RUNPATH -> $ORIGIN，并创建 libmpv.so.1 兼容链接
```

产物位于 `build/linux/x64/release/bundle/`（`md3music`、`lib/`、`data/`）。运行时请确认系统已安装 `mpv`（提供 `libmpv.so.2`）；系统托盘在存在 `libayatana-appindicator3.so.1` 时启用，缺失时自动降级为普通窗口。可选的桌面菜单注册：

```bash
cd build/linux/x64/release/bundle
./install-desktop-entry.sh
```

***

## 📁 项目结构

```
md3Music/
├── lib/                        # Flutter 应用代码
│   ├── main.dart               # 应用入口
│   ├── app.dart                # 主应用组件
│   ├── core/                   # 核心模块
│   │   ├── layout/             # 响应式布局
│   │   ├── services/           # 平台服务（音频/USB 独占/均衡器/DLNA 投屏/频谱/桌面歌词/词幕/小组件）
│   │   ├── theme/              # 主题配置
│   │   └── utils/              # 工具类
│   ├── data/                   # 数据层
│   │   ├── models/             # 数据模型
│   │   └── repositories/       # 数据仓库（设置/收藏/历史）
│   ├── modules/                # 功能模块
│   │   ├── home/               # 主页（每日推荐等）
│   │   ├── launchpad/          # LaunchPad 导航
│   │   ├── discover/           # 发现页
│   │   ├── charts/             # 排行榜
│   │   ├── coverflow/          # 封面流（CoverFlow 3D）
│   │   ├── player/             # 播放器（含评论视图/MV 播放）
│   │   ├── playlist/           # 歌单详情
│   │   ├── search/             # 搜索
│   │   ├── album/              # 专辑详情
│   │   ├── artist/             # 歌手详情
│   │   ├── personal_fm/        # 私人 FM
│   │   ├── ip/                 # 编辑精选
│   │   ├── audiobook/          # 听书
│   │   ├── scene/              # 场景音乐
│   │   ├── channel/            # 频道
│   │   ├── brush/              # 刷刷（竖屏视频流）
│   │   ├── user/               # 用户中心（签到/收藏/历史/听歌排行）
│   │   ├── library/            # 音乐库（本地音乐/云盘）
│   │   ├── settings/           # 设置（含均衡器）
│   │   ├── login/              # 登录
│   │   ├── onboarding/         # 新手引导
│   │   └── recognition/        # 听歌识曲
│   ├── providers/              # 状态管理
│   ├── services/               # 服务层（本地 API 客户端 / 服务器启动）
│   └── widgets/                # 公共组件
│       └── apple_lyrics/       # Apple Music 风格歌词
├── kugou_api_server/           # 嵌入式 Rust API 服务器
│   ├── rust/                   # Rust crate（tiny_http + ureq）
│   │   ├── src/
│   │   │   ├── lib.rs          # FFI/JNI 导出符号
│   │   │   ├── server.rs       # HTTP 服务器：路由分发、CORS、缓存
│   │   │   ├── modules/        # 50 个模块文件，注册 200+ 条 API 路由
│   │   │   ├── crypto.rs       # MD5/SHA1/AES/RSA 加密
│   │   │   ├── request.rs      # 上游转发（ureq）
│   │   │   └── device.rs       # 设备信息持久化
│   │   ├── tests/smoke.rs      # 本地冒烟测试
│   │   ├── build_android.sh    # 一键交叉编译脚本
│   │   └── Cargo.toml
│   └── module/                 # 旧 JS 模块（已废弃，仅供参考）
├── img/                        # 界面预览截图（README 用）
│   ├── phone/                  # 手机：md3 / applemusic / other
│   └── pad/                    # 平板：md3 / applemusic / other
├── assets/                     # 资源文件
│   ├── images/                 # 图片资源
│   └── fonts/                  # 字体文件
├── android/                    # Android 平台配置
│   └── app/src/main/
│       ├── cpp/                # USB 独占输出 C++ 驱动（CMake）
│       ├── kotlin/             # KugouApiService（启动本地服务器）/ MainActivity
│       └── jniLibs/            # libkugou_server.so（四个架构）
└── pubspec.yaml                # Flutter 配置
```

***

## 🛠️ 技术栈

| 类别           | 技术                                                               |
| ------------ | ---------------------------------------------------------------- |
| **UI 框架**    | Flutter 3.47.0+                                                  |
| **状态管理**     | Provider                                                         |
| **动效**       | m3e\_core（M3 Expressive Motion）                                  |
| **音频播放**     | just\_audio + just\_audio\_background                            |
| **音频焦点**     | audio\_session                                                   |
| **网络请求**     | Dio                                                              |
| **本地存储**     | SharedPreferences + SQLite                                       |
| **图片缓存**     | cached\_network\_image                                           |
| **嵌入式服务器**   | Rust（tiny\_http + ureq）                                          |
| **加密**       | rsa / aes / md-5 / sha1 / sha2                                   |
| **DLNA 投屏**  | dlna\_dart                                                       |
| **MV 播放**    | video\_player + chewie                                           |
| **USB 独占输出** | 原生 JNI + CMake C++（usbdevfs）                                     |
| **取色**       | palette\_generator + dynamic\_color + material\_color\_utilities |
| **桌面歌词**     | Lyricon Provider                                                 |
| **状态栏歌词**    | Flyme 状态栏 ticker（魅族私有 flag）                                      |
| **听歌识曲**     | record（录音）+ Rust PCM 预处理                                         |
| **原生通知**     | fluttertoast（Toast）                                              |
| **文件/权限**    | permission\_handler + path\_provider                             |
| **桌面快捷方式**   | quick\_actions                                                   |
| **音频均衡器**    | just\_audio 平台均衡器                                                |
| **音乐源**      | 酷狗音乐 API                                                         |

***

## ⚙️ 配置说明

### 嵌入式服务器

应用启动时自动启动本地 Rust 服务器（`libkugou_server.so`），监听 `127.0.0.1` 的**随机端口**（10000\~60000，被占用自动更换），实际端口由服务器启动后回传给应用，无需任何配置。

### 音质设置

| 音质     | 格式       | 比特率          |
| ------ | -------- | ------------ |
| 标准     | MP3      | 128 kbps     |
| 高质     | MP3      | 320 kbps     |
| 无损     | FLAC     | \~1000 kbps  |
| Hi-Res | FLAC/MKV | \~2000+ kbps |

***

## 🛠️ 开发说明

### 修改嵌入式服务器代码

1. 修改 `kugou_api_server/rust/src/` 目录下的 Rust 源代码
2. 主机编译验证：
   ```bash
   cd kugou_api_server/rust
   cargo build --release
   cargo test        # 运行测试
   cargo clippy      # 静态检查
   ```
3. 安卓交叉编译（需要 NDK）：`./build_android.sh`
4. 重新编译 App

### 添加新 API 模块

在 `kugou_api_server/rust/src/modules/` 下新建 `.rs` 文件，实现对应的 API 端点处理函数，然后在 `modules/mod.rs` 的 `register()` 中注册路由。改动前请先核对上游接口文档、`MakcRe/KuGouMusicApi` 对应模块与当前 Rust 实现。

### 调试 API 服务器

若要在本地（不嵌入 App）调试 API 服务器：

```bash
cd kugou_api_server/rust
cargo test          # 本地测试
```

***

## 🔧 常见问题

**Q: 有没有 Windows 版本？**

A: 有。可以直接从 [GitHub Releases](https://github.com/zzyoxml/md3Music/releases/latest) 下载 Windows 便携版 ZIP；也可以从公开源码自行构建。前置要求：

- **运行：Windows 10 1703（build 15063）或更高版本，x64**。更老的系统（如 Win10 1607 / LTSB 2016）缺少应用依赖的系统 API（`api-ms-win-core-console-l1-2-0.dll` 等），会提示「无法启动此程序，因为计算机中丢失 …」；便携版根目录启动器会提前拦截并给出明确提示。
- 构建：Windows 10/11 x64 + Flutter（stable）+ Rust（stable，cargo ≥ 1.85）
- Visual Studio Build Tools 2022：勾选「使用 C++ 的桌面开发」工作负载，并额外勾选 C++ ATL 组件（`flutter_secure_storage_windows` 需要 `atlstr.h`）
- 构建期间可访问 NuGet（`permission_handler_windows` 需要下载相关构建依赖）

> 便携版启动器会自动为 `App\md3Music.exe` 开启崩溃转储（WER LocalDumps，当前用户级，无需管理员权限），
> 转储落在 `%LOCALAPPDATA%\MD3Music\crash-dumps`。若程序崩溃，请把该目录下的 `.dmp` 附到 issue 里。

公开仓库不含 `scripts/md3.ps1`，请从仓库根目录直接运行独立脚本：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\tasks\windows.ps1
```

脚本会构建 Rust 桌面版 `kugou_server.dll`、Flutter Windows 应用并打包 VC++ 运行库，产物为 `build\windows\md3music-windows-<版本>.zip`。解压后运行 `md3music.exe` 即可。Android 专属功能（如 USB 独占输出、主屏小组件）在 Windows 上不可用，属预期。默认产物不含 3D 封面（`kDepthCoverAvailable` 为 false）；需要时加 `-With3D`，脚本会按固定版本下载 ONNX Runtime 运行时并把深度模型一起打进包里。

私有开发仓还提供 `scripts/md3.ps1 windows-fast`（等价于 `scripts/tasks/windows_fast.ps1`）：复用 Flutter/CMake 增量缓存、按需构建 Rust，输出到 `build\windows-fast`，用于本地快速验证，不替代正式发布包。

**Q: 下一曲频繁切歌提示只能看MV，或者播放只有1min内有声音**
A: 登录过期或者没有签到成功会员

**Q: 应用启动后无法搜索或播放音乐？**

A: 检查日志确认 Rust 服务器是否成功启动。在 Android Studio Logcat 中搜索 `KugouApiService` 查看启动日志。

**Q: 登录功能无法使用？**

A: 登录/注册/验证码已全部本地化：由嵌入式 Rust 服务器直连酷狗官方接口处理，不再依赖第三方云端。请确保设备可正常联网，并在 Logcat 中搜索 `KugouApiService` 确认本地服务器已成功启动。

**Q: 如何修改 API 服务器代码？**

A: 修改 `kugou_api_server/rust/src/` 下的 Rust 代码，运行 `cargo build --release` 编译验证，安卓侧执行 `./build_android.sh` 交叉编译，再重新编译 App。

**Q: 为什么 Rust 服务器需要 NDK？**

A: Rust 的 TLS 依赖（`ring` crate）需要交叉编译为 Android 平台的 `.so` 文件。NDK 提供了 `aarch64-linux-android-clang` 等交叉编译工具链。

**Q: 设置里找不到「状态栏歌词」开关？**

A: 该开关仅在魅族 Flyme 机型上出现（由设备能力探测决定），其他品牌不显示。

## 🤝 致谢

- [EchoMusic](https://github.com/hoowhoami/EchoMusic) — UI 设计和架构参考
- [KuGouMusicApi](https://github.com/MakcRe/KuGouMusicApi) — API 代理服务
- [apple-music-like-lyrics](https://github.com/amll-dev/applemusic-like-lyrics) — Apple Music 风格逐字歌词渲染参考
- [Lyricon](https://github.com/tomakino/lyricon) — 桌面歌词 Provider（词幕 / 悬浮歌词）
- [SuperLyric](https://github.com/HChenX/SuperLyric) — 系统级实时歌词（Lyricon/SuperLyric 协议）
- [LyricInfo](https://github.com/limczhh/LyricInfo) — 蓝牙歌词（AVRCP/LyricInfo 歌词推送参考）
- [Lyrico](https://github.com/Replica0110/Lyrico) — 本地音乐标签编辑 / Lyrico 外部编辑协作
- [ColorOS-Live-Lyrics-Bridge](https://github.com/Andrea-lyz/ColorOS-Live-Lyrics-Bridge) — ColorOS 息屏歌词桥接（lyricInfo 开放协议参考）
- [AM-Lyrics-for-Flyme](https://github.com/liz963/AM-Lyrics-for-Flyme) / [FlymeLyricBridge](https://github.com/linjunyou04/FlymeLyricBridge) — 魅族 Flyme 状态栏歌词的独立实现，用于机制交叉验证
- [m3e\_core](https://github.com/Mudit200408/m3e_core) — MD3E UI核心库
- [m3\_expressive](https://github.com/fabric-apps/m3_expressive) — MD3E 补充组件（M3UndoPill 撤销条、容器变换转场）
- [prism\_ui](https://github.com/chen08209/prism_ui) — iOS 风格液态玻璃 UI 组件库（液态玻璃效果、导航 Dock、锚定弹层菜单等组件）
- [MaterialKolor](https://github.com/jordond/MaterialKolor) — 莫奈取色 / Material Design 3 动态配色
- [tiny\_http](https://github.com/tiny-http/tiny-http) — Rust HTTP 服务器
- [ureq](https://github.com/algesten/ureq) — Rust HTTP 客户端
- [decent-player](https://github.com/Ma145/decent-player) — USB 独占音频输出（DAC 独占驱动 C++/Kotlin 移植自其 `decent-usb-audio-driver`）
- [infplayer](https://github.com/Shiqi-SQ/infplayer) — 自动混音（AutoMix）无缝过渡参考（BPM 自相关检测、拍点吸附、保音高变速对拍、等功率淡化曲线）
- [Depth-Anything-ONNX](https://github.com/fabio-sim/Depth-Anything-ONNX) — 深度估计模型 ONNX 导出与推理参考
- [ShengChao](https://github.com/wwd0103/ShengChao) — 3D景深封面实现参考
- [MI-GAN](https://github.com/Picsart-AI-Research/MI-GAN) — 3D景深封面补全模型
- [myune\_music\_android](https://github.com/baishu136/myune_music_android) — AM歌词字内渐变效果和流动背景参考
- [Pear-Wall](https://github.com/Nevodev/Pear-Wall) — 「梨形网格」动态流光背景（旋转封面网格捏合形变与调色，Apache-2.0，参考移植自 v1.5）
- [Lyricify-Backgrounds](https://github.com/WXRIW/Lyricify-Backgrounds) — 梨形网格预设控制点来源（经 Pear-Wall 致谢保留署名，Apache-2.0）
- [FlamingoSank](https://github.com/Yos-X/FlamingoSank) — 系统播控中心（输出切换器）ROM 自适应唤起参考（小米妙播 / 三星 MediaActivity / AOSP 分档，GPL-3.0）
- [media-kit](https://github.com/Moriafly/media-kit) — 小米妙播可用性探测参考
- [BoomingMusic](https://github.com/mardous/BoomingMusic) / [ArchiveTune](https://github.com/rukamori/ArchiveTune) — 播控面板启动失败回退与 Android 11+ 包可见性处理参考
- [Mornye](https://github.com/mornyeapp/Mornye) — 年度回顾与歌词分享卡片的设计与交互参考（LGPL-3.0 / GPL-3.0）
- [lyric-card-generator](https://github.com/spacedge/lyric-card-generator) — 歌词分享卡片的模板、封面动态取色与中文断行排版参考（AGPL-3.0）
- [MotionPhotoStudio](https://github.com/yingxingyswx-design/MotionPhotoStudio) — 歌词分享卡片实况照片（Android Motion Photo 1.0 单文件）的 XMP 字段与封装格式参考（MIT）
- [flutter\_quick\_video\_encoder](https://github.com/chipweinberger/flutter_quick_video_encoder) — 实况照片逐帧视频编码的 MediaCodec 流程与 RGBA→YUV420 转换口径参考（Unlicense）
***

## 👥 贡献者

感谢所有为 MD3Music 做出贡献的朋友：

<p align="center">
  <a href="https://github.com/zzyoxml"><img src="https://avatars.githubusercontent.com/u/137420502?v=4&s=80" width="80" height="80" alt="zzyoxml" title="zzyoxml" /></a>
  <a href="https://github.com/Little-White3110"><img src="https://avatars.githubusercontent.com/u/53994162?v=4&s=80" width="80" height="80" alt="Little-White3110" title="Little-White3110" /></a>
  <a href="https://github.com/Saul-Soul"><img src="https://avatars.githubusercontent.com/u/155223948?v=4&s=80" width="80" height="80" alt="Saul-Soul" title="Saul-Soul" /></a>
  <a href="https://github.com/LyonHyrik"><img src="https://avatars.githubusercontent.com/u/309263464?v=4&s=80" width="80" height="80" alt="LyonHyrik" title="LyonHyrik" /></a>
  <a href="https://github.com/Andrea-lyz"><img src="https://avatars.githubusercontent.com/u/52863141?v=4&s=80" width="80" height="80" alt="Andrea-lyz" title="Andrea-lyz" /></a>
  <a href="https://github.com/7tattoo"><img src="https://avatars.githubusercontent.com/u/122350933?v=4&s=80" width="80" height="80" alt="7tattoo" title="7tattoo" /></a>
  <a href="https://github.com/sdawhk"><img src="https://avatars.githubusercontent.com/u/147570195?v=4&s=80" width="80" height="80" alt="sdawhk" title="sdawhk" /></a>
  <a href="https://github.com/LightEastDS"><img src="https://avatars.githubusercontent.com/u/133585339?v=4&s=80" width="80" height="80" alt="LightEastDS" title="LightEastDS" /></a>
  <a href="https://github.com/DaltonChen6"><img src="https://avatars.githubusercontent.com/u/175537739?v=4&s=80" width="80" height="80" alt="DaltonChen6" title="DaltonChen6" /></a>
  <a href="https://github.com/coolxitech"><img src="https://avatars.githubusercontent.com/u/20185794?v=4&s=80" width="80" height="80" alt="coolxitech" title="coolxitech" /></a>
  <a href="https://github.com/floveey"><img src="https://avatars.githubusercontent.com/u/54261748?v=4&s=80" width="80" height="80" alt="floveey" title="floveey" /></a>
  <a href="https://github.com/nn3456"><img src="https://avatars.githubusercontent.com/u/74135472?v=4&s=80" width="80" height="80" alt="nn3456" title="nn3456" /></a>
  <a href="https://github.com/huaaaajjj"><img src="https://avatars.githubusercontent.com/u/170057899?v=4&s=80" width="80" height="80" alt="huaaaajjj" title="huaaaajjj" /></a>
  <a href="https://github.com/WeiErLiTeo"><img src="https://avatars.githubusercontent.com/u/222311740?v=4&s=80" width="80" height="80" alt="WeiErLiTeo" title="WeiErLiTeo" /></a>
  <a href="https://github.com/YYan99"><img src="https://avatars.githubusercontent.com/u/74341446?v=4&s=80" width="80" height="80" alt="YYan99" title="YYan99" /></a>
  <a href="https://github.com/dwj20011206"><img src="https://avatars.githubusercontent.com/u/227370700?v=4&s=80" width="80" height="80" alt="dwj20011206" title="dwj20011206" /></a>
  <a href="https://github.com/WhiteMoon319"><img src="https://avatars.githubusercontent.com/u/194059949?v=4&s=80" width="80" height="80" alt="WhiteMoon319" title="WhiteMoon319" /></a>
</p>

***

## 📄 许可证

本项目采用 [GNU AGPL-3.0](LICENSE) 许可证。

***

**Made with ❤️ by zzyoxml**
