#!/usr/bin/env bash
# 修正 Flutter Linux release bundle 的运行时路径（在构建机上执行，打包前）：
# 1) Flutter 生成的插件 .so 的 RUNPATH 默认指向构建机的 ephemeral 目录（对外分发无效），
#    改为 $ORIGIN，让插件从自己所在的 bundle/lib 找同目录库；
# 2) media_kit_video 的 Linux 插件对 libmpv.so.1 有硬链接依赖（Ubuntu libmpv1 的 soname），
#    而 CachyOS/Arch 的 mpv 包只提供 libmpv.so.2。这里在 bundle/lib 放兼容符号链接
#    libmpv.so.1 -> /usr/lib/libmpv.so.2：CachyOS 直接命中 libmpv.so.2；
#    Ubuntu 等该路径不存在时，动态加载器跳过坏链接，继续在系统目录找到真正的 libmpv.so.1。
# 用法：bash linux/fix_bundle_runtime.sh [bundle目录]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BUNDLE="${1:-$HERE/../build/linux/x64/release/bundle}"
if [ ! -d "$BUNDLE/lib" ]; then
  echo "找不到 bundle/lib：$BUNDLE" >&2
  exit 1
fi
if command -v patchelf >/dev/null 2>&1; then
  for f in "$BUNDLE"/lib/lib*.so; do
    rp="$(readelf -d "$f" | sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p')"
    case "$rp" in
      *ephemeral*) patchelf --set-rpath '$ORIGIN' "$f"; echo "RUNPATH -> \$ORIGIN: $(basename "$f")" ;;
    esac
  done
else
  echo "警告：未安装 patchelf，插件 RUNPATH 未修正（Ubuntu 本机可用，跨发行版分发可能有硬编码路径）" >&2
fi
ln -sfn /usr/lib/libmpv.so.2 "$BUNDLE/lib/libmpv.so.1"
echo "libmpv.so.1 -> /usr/lib/libmpv.so.2 兼容链接已就位：$BUNDLE/lib/libmpv.so.1"
