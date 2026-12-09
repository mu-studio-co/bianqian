#!/usr/bin/env bash
# 便签回帖 · Lua 契约测试统一入口 (I1b 根治)
#
# 为什么有这个文件: tests/*.lua 会把全局 `hs` 换成 mock。2026-11-30 曾用
# `hs -c dofile(...)` 在活的 Hammerspoon 里跑, 覆盖了 live hs, 用户热键
# 死了约 1 分钟。规矩: Lua 契约测试**只在独立解释器里跑**, 绝不进活 HS。
# 改 overlay_controller.lua 后, 对活 HS 只允许 loadfile 语法检查(只 parse):
#   hs -c "local f,e=loadfile('<abs path>'); return f and 'ok' or e"
#
# 版本差: Hammerspoon 内嵌 Lua 5.4, 本机独立解释器是 Homebrew lua 5.5.x。
# 契约测试不碰 5.5 新特性所以目前一致; 真撞上 5.4/5.5 行为分歧再考虑
# `brew install lua@5.4` 并用 LUA=... 指过去(评审 2026-11-30 裁定: 不预装)。
#
# 用法: tests/run_lua.sh            # 跑全部 tests/*.lua
#       tests/run_lua.sh tests/x.lua  # 跑指定文件
#       LUA=/path/to/lua tests/run_lua.sh
# —— 2026-11-30
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LUA="${LUA:-$(command -v lua || true)}"
if [[ -z "$LUA" || ! -x "$LUA" ]]; then
  echo "run_lua.sh: 找不到独立 lua 解释器 (brew install lua, 或设 LUA=)" >&2
  exit 2
fi
case "$LUA" in
  *Hammerspoon*|*/hs) echo "run_lua.sh: 拒绝用 Hammerspoon 跑测试: $LUA" >&2; exit 2 ;;
esac

if [[ $# -gt 0 ]]; then files=("$@"); else files=("$ROOT"/tests/*.lua); fi

echo "lua: $LUA ($("$LUA" -v 2>&1 | head -1)) · HS 内嵌为 5.4"
pass=0; fail=0
for file in "${files[@]}"; do
  if output="$("$LUA" "$file" 2>&1)"; then
    pass=$((pass + 1)); echo "PASS ${file#"$ROOT"/}"
  else
    fail=$((fail + 1)); echo "FAIL ${file#"$ROOT"/}"; echo "$output" | sed 's/^/    /'
  fi
done
echo "lua suites: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
