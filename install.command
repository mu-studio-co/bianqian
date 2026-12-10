#!/bin/zsh

# 便签回帖 · macOS one-click installer
# Double-click in Finder, or run: ./install.command

set -u

SCRIPT_DIR="${0:A:h}"
HS_DIR="$HOME/.hammerspoon"
INSTALL_DIR="$HS_DIR/bianqian"
INIT_FILE="$HS_DIR/init.lua"
VENV_DIR="$HOME/.local/share/bianqian/venv"
HELPER="$SCRIPT_DIR/installer_helper.py"
ISSUES=()

info() { print -P "%F{39}→%f $*" }
good() { print -P "%F{76}✓%f $*" }
warn() { print -P "%F{214}!%f $*" }
fail() { print -P "%F{196}✗%f $*"; ISSUES+=("$*") }

pause_at_end() {
  if [[ -t 0 ]]; then
    print
    read -r "?按回车关闭这个窗口…"
  fi
}

find_brew() {
  local found
  found="$(command -v brew 2>/dev/null || true)"
  if [[ -n "$found" && -x "$found" ]]; then print -r -- "$found"; return 0; fi
  for found in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$found" ]]; then print -r -- "$found"; return 0; fi
  done
  return 1
}

has_hammerspoon() {
  [[ -d /Applications/Hammerspoon.app || -d "$HOME/Applications/Hammerspoon.app" ]]
}

find_hs_cli() {
  local found
  found="$(command -v hs 2>/dev/null || true)"
  if [[ -n "$found" && -x "$found" ]]; then print -r -- "$found"; return 0; fi
  for found in \
    /opt/homebrew/bin/hs \
    /usr/local/bin/hs \
    /Applications/Hammerspoon.app/Contents/Frameworks/hs/hs \
    "$HOME/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs"; do
    if [[ -x "$found" ]]; then print -r -- "$found"; return 0; fi
  done
  return 1
}

required=(
  overlay_controller.lua
  bianqian_c.py
  overlay_bridge.py
  anchor_store.py
  orphan_gc.py
  capture_diag.py
  bench_ux9.py
  note_prompt_keys.js
  coord_engine.py
  menubar_panel.lua
  settings_panel.html
  strings.lua
  README.md
)

if [[ "${1:-}" == "--self-test" ]]; then
  python3 "$HELPER" self-test "$SCRIPT_DIR"
  exit $?
fi

print "便签回帖 · 一键安装"
print "=================="

for file in $required "$HELPER"; do
  if [[ ! -f "$SCRIPT_DIR/$file:t" ]]; then
    fail "安装包不完整：缺少 $file:t"
  fi
done
if (( ${#ISSUES} )); then pause_at_end; exit 1; fi

BREW="$(find_brew || true)"
if has_hammerspoon; then
  good "已找到 Hammerspoon"
elif [[ -n "$BREW" ]]; then
  info "正在用 Homebrew 安装 Hammerspoon…"
  if "$BREW" install --cask hammerspoon; then
    good "Hammerspoon 安装完成"
  else
    fail "Hammerspoon 安装失败；请到 https://www.hammerspoon.org 下载后重跑"
  fi
else
  fail "未找到 Hammerspoon 或 Homebrew。请先从 https://www.hammerspoon.org 安装 Hammerspoon，再双击本文件"
fi

if [[ -n "$BREW" ]]; then
  BREW_PREFIX="$("$BREW" --prefix 2>/dev/null || true)"
  [[ -n "$BREW_PREFIX" ]] && export PATH="$BREW_PREFIX/bin:$PATH"
fi

PYTHON3="$(command -v python3 2>/dev/null || true)"
if [[ -z "$PYTHON3" && -n "$BREW" ]]; then
  info "正在用 Homebrew 安装 Python…"
  if "$BREW" install python; then
    BREW_PREFIX="$("$BREW" --prefix)"
    export PATH="$BREW_PREFIX/bin:$PATH"
    PYTHON3="$(command -v python3 2>/dev/null || true)"
  fi
fi
if [[ -z "$PYTHON3" ]]; then
  fail "未找到 python3；请安装 Python 3 后重跑"
  pause_at_end
  exit 1
fi
good "Python: $PYTHON3"

mkdir -p "$VENV_DIR:h" "$HS_DIR" "$INSTALL_DIR/runtime"
VENV_PYTHON="$VENV_DIR/bin/python3"
if [[ ! -x "$VENV_PYTHON" ]]; then
  info "正在建立便签专用 Python 环境…"
  if ! "$PYTHON3" -m venv "$VENV_DIR"; then
    fail "无法建立 Python venv"
    pause_at_end
    exit 1
  fi
fi

if "$VENV_PYTHON" -c 'import iterm2' 2>/dev/null; then
  good "Python iterm2 依赖已就绪"
else
  info "正在安装 Python iterm2 依赖…"
  if "$VENV_PYTHON" -m pip install iterm2; then
    good "Python iterm2 依赖安装完成"
  else
    fail "iterm2 依赖安装失败；请检查网络后重跑"
    pause_at_end
    exit 1
  fi
fi

info "正在布置运行文件…"
COPY_FAILED=0
for file in $required; do
  if ! cp "$SCRIPT_DIR/$file" "$INSTALL_DIR/$file"; then
    fail "复制失败：$file"
    COPY_FAILED=1
  fi
done
if (( COPY_FAILED )); then pause_at_end; exit 1; fi
chmod 755 "$INSTALL_DIR/bianqian_c.py" "$INSTALL_DIR/overlay_bridge.py"
[[ -f "$INSTALL_DIR/runtime/anchors.json" ]] || print '{}' > "$INSTALL_DIR/runtime/anchors.json"
if ! "$VENV_PYTHON" "$HELPER" write-config \
  "$INSTALL_DIR/install_config.json" "$VENV_PYTHON" >/dev/null; then
  fail "无法写入 Python 运行配置"
  pause_at_end
  exit 1
fi
good "运行文件已安装到 $INSTALL_DIR"

if ! INIT_RESULT="$("$VENV_PYTHON" "$HELPER" inject-init "$INIT_FILE")"; then
  fail "无法更新 $INIT_FILE"
  pause_at_end
  exit 1
fi
if [[ "$INIT_RESULT" == *'"changed": true'* ]]; then
  good "已写入 Hammerspoon 配置（原配置若存在已自动备份）"
else
  good "Hammerspoon 配置已是最新，无需重复写入"
fi

API_ENABLED="$(defaults read com.googlecode.iterm2 EnableAPIServer 2>/dev/null || true)"
if [[ "${BIANQIAN_SKIP_LIVE_CHECKS:-0}" == "1" ]]; then
  good "测试模式：跳过 iTerm2 / Hammerspoon 实机检查"
elif [[ "$API_ENABLED" == "1" ]]; then
  good "iTerm2 Python API 已开启"
else
  ISSUES+=("iTerm2 Python API 尚未开启")
  warn "iTerm2 Python API 尚未开启，请按这条路线勾选："
  print "    iTerm2"
  print "      └─ Settings"
  print "          └─ General"
  print "              └─ Magic"
  print "                  └─ ☑ Enable Python API"
fi

if has_hammerspoon && [[ "${BIANQIAN_SKIP_LIVE_CHECKS:-0}" != "1" ]]; then
  HS_WAS_RUNNING=0
  pgrep -x Hammerspoon >/dev/null 2>&1 && HS_WAS_RUNNING=1
  # v1.1.3: only launch when it isn't running. `open -a` on a running app sends
  # a reopen event, and Hammerspoon answers it by showing its Console window,
  # which then drags full-screen users to the Console's Space. Running → reload only.
  if [[ "$HS_WAS_RUNNING" == "0" ]]; then
    open -g -a Hammerspoon >/dev/null 2>&1 || true
    sleep 2
  fi
  HS_CLI="$(find_hs_cli || true)"
  if [[ "$HS_WAS_RUNNING" == "1" && -n "$HS_CLI" ]]; then
    # hs.reload() invalidates the IPC reply port, so its command may exit
    # non-zero even on success. The following fresh status query is the proof.
    "$HS_CLI" -t 5 -c 'hs.reload()' >/dev/null 2>&1 || true
    sleep 2
  fi
  if [[ -n "$HS_CLI" ]] && \
    "$HS_CLI" -t 5 -c 'return bianqianOverlay ~= nil and bianqianOverlay.status().running' \
      2>/dev/null | grep -q true; then
    good "Hammerspoon 已加载便签配置"
  else
    ISSUES+=("Hammerspoon 配置需要手动重载一次")
    warn "请点 Hammerspoon 菜单栏图标 → Reload Config；然后重新运行安装器复检"
  fi
  warn "首次使用若弹出权限提示，请在 系统设置 → 隐私与安全性 → 辅助功能 中允许 Hammerspoon"
fi

info "正在自检 Python 与 bridge…"
if "$VENV_PYTHON" "$HELPER" self-test "$INSTALL_DIR" >/dev/null; then
  good "核心文件与配置幂等性检查通过"
else
  fail "核心文件自检失败"
fi

if [[ "${BIANQIAN_SKIP_LIVE_CHECKS:-0}" == "1" ]]; then
  good "测试模式：跳过 bridge 实机空跑"
elif [[ "$API_ENABLED" == "1" ]] && { pgrep -x iTerm2 >/dev/null 2>&1 || pgrep -f 'iTerm\.app/Contents/MacOS/iTerm' >/dev/null 2>&1; }; then
  if "$VENV_PYTHON" "$HELPER" probe "$INSTALL_DIR/bianqian_c.py" --timeout 15 >/dev/null; then
    good "bridge 空跑通过"
  else
    ISSUES+=("bridge 尚未连通")
    warn "bridge 尚未连通；确认 iTerm2 已打开并允许 Python API 连接后，再重跑安装器"
  fi
else
  warn "未执行 bridge 空跑：请先打开 iTerm2 并开启 Python API；重跑安装器即可复检"
fi

print
if (( ${#ISSUES} == 0 )); then
  good "安装成功。按住 ⌥Option 拖选文字，再按 ⌘⇧A 开始批注"
else
  warn "主体已安装，但还差 ${#ISSUES} 项："
  for issue in $ISSUES; do print "  - $issue"; done
  print "处理后重新双击 install.command；重复运行不会生成重复配置。"
fi

pause_at_end
