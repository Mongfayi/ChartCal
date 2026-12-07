#!/bin/bash
# ChartCal 冒烟测试：三条断言，覆盖 分析/配置库/移除、校正+导出、命令行导出。
# 用法: ./tests/smoke.sh [照片A] [照片B]
set -uo pipefail
cd "$(dirname "$0")/.."

BIN="./bin/ChartCal"
A="${1:-$HOME/Downloads/IMG_7526.DNG}"
B="${2:-$HOME/Downloads/IMG_7527.DNG}"
TMP="$(mktemp -d)"
OUT="$TMP/out"
FAIL=0

ok()  { printf "  \033[32m✓\033[0m %s\n" "$1"; }
bad() { printf "  \033[31m✗\033[0m %s\n" "$1"; FAIL=1; }

if [ ! -x "$BIN" ]; then
  echo "先编译：./build.sh" >&2
  exit 2
fi
if [ ! -f "$A" ]; then
  echo "找不到测试照片 $A（可用参数指定）" >&2
  exit 2
fi

echo "== 1/4 分析 · 配置库 · 移除"
SEL=$(CHARTCAL_TESTKIT=1 CHARTCAL_SELFTEST=1 "$BIN" "$A" "$B" 2>&1 | grep '^SELFTEST' | tail -1)
echo "  $SEL"
echo "$SEL" | grep -q 'sel_ok=true'             && ok "分析完成"                     || bad "分析失败"
echo "$SEL" | grep -q 'library_after_save=2'   && ok "存配置后库中有 2 份"          || bad "配置库保存异常"
echo "$SEL" | grep -q 'library_after_delete=1' && ok "删配置后剩 1 份"              || bad "配置删除异常"
echo "$SEL" | grep -q 'items_after_remove=1'   && ok "移除照片后剩 1 张"            || bad "移除照片异常"

echo "== 2/4 校正 + 导出"
AUTO="$TMP/auto"
LOG=$(CHARTCAL_TESTKIT=1 CHARTCAL_AUTOEXPORT="$AUTO" "$BIN" "$A" "$B" 2>&1)
echo "$LOG" | grep -q 'CORRECT_DONE corrected=2' && ok "两张都完成校正"             || bad "校正未完成"
echo "$LOG" | grep -q 'AUTOEXPORT_DONE exported=2' && ok "两张都写出文件"           || bad "导出数量不对"
N=$(ls "$AUTO" 2>/dev/null | wc -l | tr -d ' ')
[ "$N" = "2" ] && ok "输出目录有 2 个文件" || bad "输出目录文件数=$N"

echo "== 3/4 手动标注四角"
MAN=$(CHARTCAL_TESTKIT=1 CHARTCAL_PROBE=1 CHARTCAL_FORCE_MANUAL=1 \
      CHARTCAL_MANUAL="0.0765,0.376;0.169,0.3747;0.1715,0.5667;0.0745,0.5693" \
      "$BIN" "$A" 2>&1 | grep '^PROBE' | head -1)
echo "  $MAN"
echo "$MAN" | grep -q '手动标注 · ΔE' && ok "四角手标出配置" || bad "手动标注没有出结果"

echo "== 4/4 命令行导出"
HEAD="$TMP/cli"
mkdir -p "$HEAD"
"$BIN" --headless "$A" --out "$HEAD" --colorimetric >/dev/null 2>&1
[ -f "$HEAD/IMG_7526_colorimetric.jpg" ] && ok "CLI 写出 colorimetric 结果" || bad "CLI 没有输出文件"

echo
if [ "$FAIL" = "0" ]; then echo "全部通过"; else echo "有失败项"; fi
rm -rf "$TMP"
exit "$FAIL"
