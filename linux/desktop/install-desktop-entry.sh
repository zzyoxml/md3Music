#!/usr/bin/env bash
# 把 MD3Music 注册到当前用户的应用程序菜单（写入 ~/.local/share，不需要 root）。
# 用法：在解压后的 bundle 目录里执行 ./install-desktop-entry.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HERE/md3music"
ICON="$HERE/data/md3music.png"
APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICON_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/128x128/apps"
mkdir -p "$APPS_DIR" "$ICON_DIR"
cp -f "$ICON" "$ICON_DIR/md3music.png"
cat > "$APPS_DIR/md3music.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=MD3Music
Comment=MD3 Music 风格的音乐播放器（Linux 移植版）
Exec="$BIN"
Icon=md3music
Terminal=false
Categories=AudioVideo;Audio;Player;
StartupWMClass=com.md3music.md3music
DESKTOP
chmod 644 "$APPS_DIR/md3music.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t "$ICON_DIR/.." >/dev/null 2>&1 || true
echo "已安装桌面入口：$APPS_DIR/md3music.desktop"
echo "图标：$ICON_DIR/md3music.png"
echo "卸载：删除这两个文件即可。"
