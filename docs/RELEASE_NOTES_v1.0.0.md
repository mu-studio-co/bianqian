# bianqian v1.0.0

The first stable release of bianqian (便签回帖), a lightweight annotation
workflow for iTerm2 and Claude Code on macOS.

## English

### The three-piece workflow

- Highlight text in iTerm2 or Claude Code.
- Pin a note to the selected text; highlights follow the text while you scroll.
- Send every note back into the prompt in one go.

### Install in three lines

1. Download and unzip the repository on a Mac with iTerm2.
2. Double-click `install.command` and follow the prompts.
3. Enable `iTerm2 → Settings → General → Magic → Enable Python API`, then allow
   bianqian to connect the first time it asks.

### Privacy: diagnostics contain zero text

**Export Diagnostics…** creates a JSON report containing only line numbers,
timings, statuses, and one-time salted row hashes. It never exports selected
text, note text, terminal content, or clipboard content.

---

## 中文

bianqian（便签回帖）的首个稳定版本：一套运行在 macOS、iTerm2 与
Claude Code 之间的轻量批注流程。

### 三件套

- 在 iTerm2 或 Claude Code 中划选文字。
- 给选中文字挂便签；滚动时高亮跟随原文移动。
- 一次把本轮全部批注回灌到输入框。

### 三行安装

1. 在装有 iTerm2 的 Mac 上下载并解压本仓库。
2. 双击 `install.command`，按提示完成安装。
3. 打开 `iTerm2 → Settings → General → Magic → Enable Python API`，首次连接时
   允许 bianqian 访问。

### 隐私：诊断导出零正文

**导出诊断…** 生成的 JSON 只含行号、时间、状态和每次导出重新加盐的行 hash；
不会导出选中文字、便签内容、终端正文或剪贴板内容。
