#!/bin/bash
# ChartCal 启动器：双击运行；也可以把 DNG/JPEG/PNG 拖到这个文件上打开。
cd "$(dirname "$0")" || exit 1

export TMPDIR="$PWD/tmp"
mkdir -p "$TMPDIR" "output"

if [ ! -x "./bin/ChartCal" ]; then
  echo "首次运行：正在编译 ChartCal（约 1 分钟）…"
  xcrun swiftc -O -module-cache-path "$TMPDIR/mcache" \
    -target arm64-apple-macos13.0 -o bin/ChartCal Sources/*.swift || {
      echo "编译失败，请确认已安装 Xcode 命令行工具（xcode-select --install）"; read -r -p "按回车退出"; exit 1; }
fi

exec ./bin/ChartCal "$@"
