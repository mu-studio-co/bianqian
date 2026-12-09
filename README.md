# Bianqian 便签

[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)
[![Platform: macOS](https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Terminal: iTerm2](https://img.shields.io/badge/terminal-iTerm2-2D2D2D)](https://iterm2.com/)

**Annotate and reply in one go — in iTerm2 + Claude Code.**

> Built on [Hammerspoon](https://www.hammerspoon.org) — after install you'll see a hammer icon 🔨 in your menu bar next to the note icon. That's Hammerspoon, the engine that draws the overlay; it's expected and safe.
>
> 基于 [Hammerspoon](https://www.hammerspoon.org) 实现——安装后菜单栏会多一个锤子图标 🔨（在便签图标旁边），那是负责绘制悬浮层的引擎，属正常现象。

Highlight text in iTerm2 / Claude Code, pin a note to it, then send all your
notes back into the prompt in one go.

> ⭐ **Help bianqian reach 75 stars.** At 75, we will prepare its
> [`homebrew-core`](https://github.com/Homebrew/homebrew-core) submission.
>
> 🎬 **Demo GIF:** coming soon · 🧋 **[Buy Me a Milk Tea](https://ko-fi.com/mustudio233)**

## Quick start (English)

1. Download and unzip this repository on a Mac with iTerm2.
2. Double-click `install.command` and follow the prompts (Hammerspoon, Python
   dependencies, permissions). A note icon appears in the menu bar when it's done.
3. In iTerm2, enable `Settings → General → Magic → Enable Python API`, and click
   **Allow** the first time Annotate asks to connect.

Then, in iTerm2:

| Shortcut | Action |
|---|---|
| `⌘⇧A` | Add a note to the current selection (hold `⌥ Option` while dragging) |
| `⌘⇧S` | Send all notes to Claude Code |
| `⌘⇧X` | Discard all notes |

Turn on **Drag to Annotate** from the menu bar to skip `⌘⇧A`: drag-select text,
then press `Enter` within 3 seconds. **Settings…** in the same menu lets you edit
the note line template, the highlight colour and strength, and the language
(English by default, 中文 available).

If a highlight lands on the wrong lines, choose **Export Diagnostics…** from the
menu bar right away. It saves a small JSON file to your Desktop with line numbers,
timings, statuses and one-time salted row hashes only — never your text — so it is
safe to send to the maintainers.

The menu bar shows just the note icon: Bianqian hides Hammerspoon's own hammer
icon, and the note menu carries **Reload Engine** and **Hammerspoon Console…**
instead. To bring the hammer back, turn off **Hide Hammerspoon Icon** in
**Settings…**.

---

以下为中文说明。

在 iTerm2 / Claude Code 里划词挂便签，攒好后一键把全部批注回灌到输入框。

## 三行安装

1. 在 Mac 上下载并解压本仓库（需要 iTerm2）。
2. 双击 `install.command`，按窗口提示完成 Hammerspoon、Python 依赖和权限设置。
3. 在 iTerm2 打开 `Settings → General → Magic → Enable Python API`；首次弹出连接授权时点“允许”。

安装器可以重复运行：它会更新运行文件，但不会重复写入 Hammerspoon 配置。原有
`~/.hammerspoon/init.lua` 会保留，并在需要修改时自动备份。

## 怎么用

三个热键就是全部：

| 快捷键 | 作用 |
|---|---|
| `⌘⇧A` | 给当前选中的文字挂一张便签 |
| `⌘⇧S` | 把攒下的便签一键回灌进 Claude Code 输入框（不会自动发送） |
| `⌘⇧X` | 清空所有便签 |

写便签时：`Enter` 保存，`Esc` 取消。保存后选区保持高亮，点高亮可重新展开，
点垃圾桶删除（会让你确认一次）。

**更顺手的「划拉建签」**（默认关闭；菜单栏便签图标 → 勾选「划拉建签」即开）：

- 鼠标拖选文字，松手后 3 秒内按 `Enter`——便签输入框直接在选区旁弹出；
- 在 Claude Code 的输入框里**空划一下**（什么都不选中）= 按 `⌘⇧S`，全部便签立刻贴进输入框。

<details>
<summary>边界细则（遇到奇怪行为再展开）</summary>

- 划拉后按 `Esc`、按其他键或超时 3 秒都会取消；之后的 `Enter` 照常发送命令，不会被接管。
- 没开「划拉建签」时，划拉不会有任何反应——不是坏了，是还没开。
- 空划拉贴入的起点和终点都要落在输入框（含上下框线）里；按住 `⌥` 划、在屏幕其它位置划、
  没有便签、建签输入框开着时都不会触发；全程不碰剪贴板。它跟「划拉建签」同一个开关。
- 输入框空着时，从提示符 `❯` 起划、把它一并选中也算空划拉：照常贴入，被复制进剪贴板的
  `❯` 会换回你原来的内容。框里已有你打的字时，只有划在空白处才贴入。
- 新会话里 Claude Code 的灰色占位提示会被当成文字，那时不触发空划拉。

- 每条引文最多保留 300 字。
- 若你在 iTerm2 里自己绑过 `⌘⇧A/S/X`，请先删掉旧绑定，避免冲突（本工具只在 iTerm2 聚焦时接管这三个热键）。
- 快速连续滚动时，高亮可能有不到一秒的轻微迟滞；重复文本无法唯一定位时会暂时隐藏而不是贴错地方。
- 分屏（split pane）、悬浮窗、最小化等非常规布局下，高亮会整体回退隐藏，不影响便签内容本身。
- 剪贴板承诺：iTerm「选中即复制」带来的覆盖会被悄悄还原；你自己 ⌘C 的内容永远不被碰；剪贴板内容不进任何日志或诊断。
- 个别机器上高亮如有固定偏移，可在 `runtime/iterm_state.json` 加 `"padding_override"` 手动校正（详见该文件旁注释）。

</details>

## 菜单栏小面板

装好后菜单栏会常驻一枚折角便签图标，点开即是：

- 当前便签条数与划拉建签开关状态；
- **批注清单**：每条显示截断的引文，点一下就在终端里展开那张便签卡片；已滚出屏幕或
  已失效的条目置灰；
- **发射回灌 / 清空便签**：与 `⌘⇧S` / `⌘⇧X` 完全同一条链路，清空前会先确认；
- **划拉建签**开关、**设置…**、**重载引擎**；
- 一行灰字热键提示（选中文字 ⌘⇧A 建签）和 **完整说明…**（打开 GitHub 上的这份说明）；
- **导出诊断…**：高亮落错行时马上点它，桌面会多一个 `annotate-diagnostics-*.json`
  （只有行号、时间、状态和每次导出换盐的行 hash，不含任何正文），发给维护者即可。
  诊断常开、只追加写 `runtime/diag/capture.jsonl`（约保留最近 50 条），不额外调 iTerm2 API。
- **Hammerspoon 控制台…**：垫在菜单最底，排错用。

菜单栏只留这一枚便签：便签会隐藏 Hammerspoon 自己的锤子图标（重载、控制台都已搬进便签菜单）。
想找回锤子，在「设置…」里关掉「隐藏 Hammerspoon 图标」即可；万一便签加载失败，锤子会自动恢复。

「设置…」小窗里可以改这些，改动自动保存、即时生效，`Esc` 关闭：
界面语言（默认英文，可切中文）、回灌行模版（带实时预览）、划拉建签开关、隐藏 Hammerspoon 图标、高亮颜色与浓度。

原来的 `⌥ Option` 拖选 + `⌘⇧A` 路径完整保留：

| 热键 | 动作 |
|---|---|
| `⌘⇧A` | 给当前选区新增便签 |
| `⌘⇧S` | 把本轮全部便签回灌到 Claude Code，成功后清场 |
| `⌘⇧X` | 丢弃本轮全部便签 |

有便签的选中文字会显示半透明暗橙色填色，文字仍清晰可读。多行选区按常见文档批注方式
分别覆盖首行选区起点至行尾、中间整行、末行行首至选区终点。点一下标记段可展开便签；
再点标记段或便签卡片可收起，展开后点红色 `×` 可删除单条。很短的选区仍保留至少
44pt 的透明点击热区，但可见填色严格贴着原选区。

想换标记颜色，最方便是用菜单栏「设置…」里的色板；也可以手动在 `template.txt`
同一运行目录新建 `appearance.json`：

```json
{
  "marker": {
    "mode": "fill",
    "color": "#B85C1E",
    "alpha": 0.28,
    "stroke_width": 2
  }
}
```

`mode` 可选 `fill`（默认）或 `outline`（只画框）；默认填色 alpha 为 `0.28`，默认描边
alpha 为 `0.92`。颜色须为六位十六进制；坏配置会安全回退到默认暗橙填色。

色板只列五色：焦糖 `#B85C1E`（默认，深浅色都 0.28）和
苹果蓝 `#0a84ff`、堇紫 `#7c6cff`、珊瑚 `#ff7a59`、青碧 `#14b8a6`（浅色 0.20、深色 0.28，
跟随系统外观）。点色块会写入 `"preset"` 并清掉手调浓度；之后拖浓度滑杆，手调值优先。
描边模式不套用预设浓度。手写的任意 `color` 照旧可用。

## 批注回灌格式

默认一行一条：`1. "选中的话" - 批注`。想换格式，最方便是在菜单栏「设置…」里直接改；也可以在运行目录（`~/.hammerspoon/bianqian/`）放一个 `template.txt`，内容为单条批注的行模版，可用占位符 `{i}`（序号）、`{quote}`（选中文本）、`{note}`（批注）。模版出错时自动回退默认格式。

## 安装位置

- 运行文件：`~/.hammerspoon/bianqian/`
- Python 专用环境：`~/.local/share/bianqian/venv/`
- Hammerspoon 入口：`~/.hammerspoon/init.lua` 中的 managed block

项目宪法：**优雅！**

## Contact / 联系

Questions, bug reports and diagnostics files: **mu233.studio.co@gmail.com** — or open a GitHub issue.

问题、bug 报告与诊断文件：**mu233.studio.co@gmail.com**，或直接开 issue。
