# Bianqian 便签

**Annotate and reply in one go — in iTerm2 + Claude Code.**

> Built on [Hammerspoon](https://www.hammerspoon.org) — after install you'll see a hammer icon 🔨 in your menu bar next to the note icon. That's Hammerspoon, the engine that draws the overlay; it's expected and safe.
> 基于 [Hammerspoon](https://www.hammerspoon.org) 实现——安装后菜单栏会多一个锤子图标 🔨（在便签图标旁边），那是负责绘制悬浮层的引擎，属正常现象。

[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)
[![Platform: macOS](https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Terminal: iTerm2](https://img.shields.io/badge/terminal-iTerm2-2D2D2D)](https://iterm2.com/)

Highlight text in iTerm2 / Claude Code, pin a note to it, then send all your
notes back into the prompt in one go.

> ⭐ **Help bianqian reach 75 stars.** At 75, we will prepare its
> [`homebrew-core`](https://github.com/Homebrew/homebrew-core) submission.
>
> 🎬 **Demo GIF:** coming soon · 🧋 **Buy Me a Milktea:** link coming soon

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

</details>

## 菜单栏小面板

装好后菜单栏会常驻一枚折角便签图标，点开即是：

- 当前便签条数与划拉建签开关状态；
- **批注清单**：每条显示截断的引文，点一下就在终端里展开那张便签卡片；已滚出屏幕或
  已失效的条目置灰；
- **发射回灌 / 清空便签**：与 `⌘⇧S` / `⌘⇧X` 完全同一条链路，清空前会先确认；
- **划拉建签**开关、**设置…**、重载配置、打开本 README；
- **导出诊断…**：高亮落错行时马上点它，桌面会多一个 `annotate-diagnostics-*.json`
  （只有行号、时间、状态和每次导出换盐的行 hash，不含任何正文），发给维护者即可。
  诊断常开、只追加写 `runtime/diag/capture.jsonl`（约保留最近 50 条），不额外调 iTerm2 API。

「设置…」小窗里可以改这些，改动自动保存、即时生效，`Esc` 关闭：
界面语言（默认英文，可切中文）、回灌行模版（带实时预览）、划拉建签开关、高亮颜色与浓度。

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

## 批注回灌格式

默认一行一条：`1. "选中的话" - 批注`。想换格式，最方便是在菜单栏「设置…」里直接改；也可以在运行目录（`~/.hammerspoon/bianqian/`）放一个 `template.txt`，内容为单条批注的行模版，可用占位符 `{i}`（序号）、`{quote}`（选中文本）、`{note}`（批注）。模版出错时自动回退默认格式。

## 已知边界

- Claude Code 的 TUI 滚动通过可视区签名跟踪；标记通常会在 200ms 内跟随，快速连续滚动时
  可能有轻微迟滞。重复文本无法唯一定位时会暂时隐藏而不会误贴，滚回唯一位置后恢复。
- 每条引用最多保留 300 字。
- 引文进入账本前会把 NBSP、thin/narrow space、Unicode space separators、换行/Tab 与 U+200B
  统一成普通空格（该 iTerm2 主机也会用 NUL 表示终端空白），并清除其余 C0/C1 控制符；发射前再防御性归一化一次。原始前 96 个码位及替换记录保存在
  `pending_selection.json.quote_text_diagnostic`，便于排查不同 iTerm2 版本的选区编码。
- Hammerspoon 只在 iTerm2 聚焦时接管热键；请删除 iTerm2 内旧版同名
  `⌘⇧A/S/X` key bindings，避免冲突。
- 纵向贴线自 WP7 起运行时自动标定：每次 ⌘⇧A 直接读取当前选中文字的 macOS
  `AXBoundsForRange`，结合选区行号反求实际 top 与 cell height；这套 bounds 和 Hammerspoon 窗口
  使用同一个全局多屏坐标系，不再依赖不同 iTerm2 版本的 `session.frame` chrome 语义。AX 取证
  不可用时才回退 iTerm2 API 的会话区位置与尺寸，再失败则使用内置标定常数。若个别机器仍有偏移，
  可在 `runtime/iterm_state.json`
  手动加 `"padding_override": {"pad_top": …, "pad_bottom": …, "cell_h": …}` 覆盖
  （优先级最高；旧版遗留的 `"padding"` 键已不再生效）。
- 便签卡按钮（UX#13，2026-12-02）：右上角灰色「−」是**收起**，内容都在，点高亮就原样展开；右下角垃圾桶
  是**删除**，要点两次——第一次变成红色「删除？」，3 秒内再点才删，不点自动复原。鼠标移到按钮上，卡片
  底部会写明它是做什么的。点高亮、点卡片按钮都是一下见效：点击带来的短暂焦点切换不再把高亮和便签清掉
  （UX#14，2026-12-03）；点去别的 app 仍照常隐藏。每次因焦点清屏会在 `runtime/diag/focus_clear.jsonl`
  记一笔（只有路径、前台类别和距上次点击的毫秒数），随「导出诊断…」导出。
- 剪贴板（UX#12，2026-12-02）：iTerm 的「选中即复制」会把划拉的句子放进剪贴板。划拉建签时，便签在
  开始划拉那一刻只在内存里记下剪贴板原样，输入框关闭时——仅当剪贴板这期间只被 iTerm 自动复制过那一次、
  且内容就是这次的引文——把原来的内容还回去。你自己 ⌘C、⌥+划拉复制的内容永远不会被动；iTerm 的这个
  设置开着关着都行。剪贴板内容不写进任何日志或诊断。
- 建签零丢字（UX#10，2026-12-02）：按下建签键（或划拉后回车）**立刻弹出输入框**，选区读取在后台并行，
  引文稍后补上；输入框就绪前敲的键会先接住，就绪后按原顺序送进去（中文输入法照常组字）。带 ⌘/⌃ 的
  快捷键不拦。这段时间按 Esc 等于取消这次建签，不会把 Esc 发给 iTerm。选区读取失败时窗不关、字不丢，
  框里直接提示原因。每次建签的各段耗时（不含正文）记在 `runtime/diag/prompt_timing.jsonl`，也会随
  「导出诊断…」一起导出。输入框开着的整段时间里（不只是选区读取期间）高亮暂停刷新，关窗后立刻补画一次——
  刷新要同步问 iTerm 窗口位置，iTerm 忙时会卡住 1 秒多，正好吞掉打字（UX#10e，2026-12-03）。万一某次
  建签流程没正常收尾，30 秒后自动恢复刷新，并在诊断里记一笔 `hold_fuse_fired`。
- 滚动跟随（UX#9，2026-12-02）：tracker 闲时 6.25Hz，屏上有便签且画面在动、或刚收到滚轮时升到
  8Hz，静止 1.5 秒后降回；重画改为节流（≥50ms 合一帧），只是位置变了就平移已有高亮而不重建。
  非 tmux 的普通 iTerm 会话里，滚轮一动高亮就按"累计滚动量 × 自校准增益"整行先挪，tracker 判决
  到了以判决为准；tmux / 全屏 TUI / 撞到历史顶底时不预测。Claude Code 开全屏渲染（alternate screen）
  时也预测（UX#9b，2026-12-03）：先观察两次滚动学会"每格滚几行"再出手，滚到头（滚了但没动）就停猜、
  反向一滚恢复；在 CC 里又开 vim/less 等、或分屏时照旧不猜。滚到底还连着滚（UX#9c，2026-12-03）：
  两次判决之间高亮最多先挪"最近实际滚速的 1.5 倍"（至少 3 行、至多四分之一屏），一发现到头就当场
  回位、不再等 0.4 秒；只滚动了预期三分之一以下也当作快到头提前刹住，下一拍看到真在动就自动放开。
  想看本机开销：
  `python3 bench_ux9.py poll`（开一个临时窗测 tracker 闲/快档 CPU，测完自动关）或
  `python3 bench_ux9.py watch`（你滚动 10 秒，被动采样 Hammerspoon/iTerm2/tracker 的 CPU 与每帧延迟）。
- 纵向几何回退链（UX#7 第二病因，2026-12-02）：AX 标定 > runtime metrics > 同窗形 last-good
  （`last_good_vertical`）> 写死常数。某次选区（常见于跨行）量不出 AX 标定时**保留上一次的好标定**，
  不再清空；旧标定在会话、行数、窗尺寸或会话框（标签栏开关/全屏）变化时自动作废。落到写死常数
  说明几条路都失效了，诊断里会记 `warn: default-geometry`，命中即该查。
- 运行时快照只接受普通单 pane；split、floating、minimized、采样期间切换 tab/window 或改变布局
  都会整包回退。已标定的 21pt 行高仅在整张网格残差不超过 2.5pt 时吸附，避免把 21.2pt 等
  相近字号误认成 21pt；未吸附时使用当前会话框的实测平均行高。

## 安装位置

- 运行文件：`~/.hammerspoon/bianqian/`
- Python 专用环境：`~/.local/share/bianqian/venv/`
- Hammerspoon 入口：`~/.hammerspoon/init.lua` 中的 managed block

项目宪法：**优雅！**

## Contact / 联系

Questions, bug reports and diagnostics files: **mu233.studio.co@gmail.com** — or open a GitHub issue.

问题、bug 报告与诊断文件：**mu233.studio.co@gmail.com**，或直接开 issue。
