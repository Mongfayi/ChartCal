#!/bin/bash
# 重新编译 ChartCal
cd "$(dirname "$0")" || exit 1
export TMPDIR="$PWD/tmp"
mkdir -p "$TMPDIR" bin
xcrun swiftc -O -module-cache-path "$TMPDIR/mcache" \
  -target arm64-apple-macos13.0 -o bin/ChartCal Sources/*.swift
