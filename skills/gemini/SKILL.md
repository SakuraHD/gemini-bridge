---
name: gemini
description: >-
  调用本机桌面版 Gemini.app（经由 macOS 原生静默桥接工具 gemini-bridge，零鼠标抢占）完成生图、多格动画表、UI 美术素材、Live2D/动效素材、短视频或独立调研，拿到成品后无缝继续当前开发任务。当用户输入 /gemini，或在任务开始或执行中途需要生成视觉/视频素材、或希望将独立重活交给本机 Gemini.app 节省编程 Agent 额度时使用。
---

# `/gemini` — 调用本机 Gemini.app 完成素材与独立任务

通过本机 macOS 原生辅助功能桥接工具 `gemini-bridge`（默认安装路径 `~/.local/bin/gemini-bridge`）静默驱动桌面版 `Gemini.app`（走 Gemini.app 订阅配额，不移动鼠标、不抢前台窗口、自带互斥锁 `/tmp/gemini-bridge.lock`），完成后拿回本地成品并无缝继续当前开发工作。

> **前置检查**：
> - **macOS**：如果命令 `$HOME/.local/bin/gemini-bridge`（或 `PATH` 中的 `gemini-bridge`）不存在，请先执行一键安装脚本：
>   ```bash
>   curl -fsSL https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.sh | bash
>   ```
> - **Windows（PC）**：本文件为 macOS 桌面版 `Gemini.app` 专用技能；如果你在 Windows 上，请直接运行仓库根目录的 `install.ps1`（`irm https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.ps1 | iex`），它会自动为你安装 Windows 专属的 Playwright/API 桥接工具与 `windows/SKILL.md`。

## 适用分工

- **交给 `Gemini.app`**：生图、UI 装饰/徽章/背景/图标、多格动画表（Sprite Sheet）、Live2D/动效素材、几秒钟动态视频、大段独立调研或初稿。
- **留在当前 Agent 本地做**：改代码、调布局样式、抠图/切帧批处理、将成品接入项目、编译测试、更新预览页。
- **禁止方式**：禁止使用 AppleScript 抢窗口或模拟鼠标点击；一律使用 `gemini-bridge`。

## 省 Token 与效率铁律

1. **单次阻塞等待，严禁短间隔轮询**：生成大图、多格动画表或视频时，直接用 `--wait 360`（最长等待 6 分钟，**画完会立刻返回，不会硬等**）。禁止隔几秒反复调用工具查询“好了没”。
2. **同画风/共享参考图合并一次发**：共享同一套参考图和画风的多张素材（如动画表 A+B、同套按钮/装饰），合并在**同一次** Gemini 任务中连续生成并分别保存，省去重复冷启动和重读参考图。
3. **分级验收素材**：查看生成的图片或视频时，中间抽查默认用低/中分辨率（如 `low` / `medium`）；仅最终总览或抠图边缘精检时才用 `high`。
4. **无需界面上传参考图，默认不传 `--folder`**：`Gemini.app`（Neon）可直接按**本机绝对路径**读写文件。在提示词里直接写明参考图与成品保存的绝对路径即可；**不要默认传 `--folder`**（传 `--folder` 会弹 macOS 原生菜单触发窗口置顶；不传则全程静默在后台运行）。

## 标准执行流程

### 1. 准备提示词文件（推荐）

较长或多行提示词先写入临时文件（例如 `/tmp/gemini-prompt.txt`），避免 shell 转义问题。提示词中应明确写清：
- 参考图的**本机绝对路径**（如有）；
- 画风、比例/分辨率、构图与背景要求（如需后续抠图，注明纯色高对比背景）；
- 目标输出的**本机绝对路径**（建议直接写回当前项目素材目录），并要求完成后列出已保存的文件路径。

### 2. 一键发起并等待完成

```bash
GEMINI_BRIDGE="${GEMINI_BRIDGE:-$HOME/.local/bin/gemini-bridge}"
command -v gemini-bridge >/dev/null 2>&1 && GEMINI_BRIDGE="gemini-bridge"

"$GEMINI_BRIDGE" ask \
  --new \
  --model Neon \
  --message-file /tmp/gemini-prompt.txt \
  --wait 360
```

- 短提示词可直接用 `--message "<文本>"` 替代 `--message-file`。
- 要在同一画风上下文里继续追画/改稿，用 `--task "<taskTitle>"` 替代 `--new`。
- 默认**不传 `--folder`**（靠提示词里的绝对路径读写即可，避免 macOS 菜单弹窗置顶）；仅在确需绑定项目目录时再加 `--folder "<目录名>"`（工具内置前台焦点自动还原兜底）。

### 3. 处理常见返回状态

- **`ok: true` 且已完成**：直接核对输出文件并进入第 4 步。
- **`status: "running"`（超 360 秒仍在生成）**：用 `poll` 单次长等续接，不要高频短轮询（`--min-turns <N>` 表示至少达到 N 条消息轮次，新建一问一答为 2，可直接传入 `ask` 返回的 `expectedMinTurns`，或省略默认 0）：
  ```bash
  "$GEMINI_BRIDGE" poll --task "<taskTitle>" --min-turns <N> --wait 240 --interval 3
  ```
- **遇到澄清选择题（`hasClarification: true` / `clarification`）**：
  ```bash
  "$GEMINI_BRIDGE" choose --task "<taskTitle>" --answers "1,3;2"
  # 或直接跳过让它按默认执行：
  "$GEMINI_BRIDGE" choose --task "<taskTitle>" --skip
  ```
- **遇到 `permission_blocked`**（涉及删除、合并发布、外发、花钱等高风险确认）：立即暂停并向用户说明，待用户确认后再处理。
- **提示辅助功能未授权**：提醒用户在 macOS「系统设置 → 隐私与安全性 → 辅助功能」中允许当前终端或 AI 客户端即可。

### 4. 验收并继续当前工作流

1. 检查目标路径下成品文件是否存在且非空。
2. 需要视觉核验时，先以 `low` / `medium` 分辨率抽查；仅最终成品或细节精检用 `high`。
3. 验收无误后，直接回到当前项目继续后续工作（抠图、切帧、接入代码、更新预览、跑测试等）。

## 命令速查

| 用途 | 命令 |
|---|---|
| 查看 Gemini.app 状态 | `~/.local/bin/gemini-bridge status` |
| 查看最近任务列表 | `~/.local/bin/gemini-bridge list --limit 15` |
| 新建任务并阻塞等待 | `~/.local/bin/gemini-bridge ask --new --model Neon --message-file <文件> --wait 360` |
| 续接任务并阻塞等待 | `~/.local/bin/gemini-bridge ask --task "<标题>" --message "<文本>" --wait 360` |
| 仅发送不等待 | `~/.local/bin/gemini-bridge send --new --model Neon --message "<文本>"` |
| 超时后续等 | `~/.local/bin/gemini-bridge poll --task "<标题>" --min-turns <N> --wait 240 --interval 3` |
| 回答/跳过澄清题 | `~/.local/bin/gemini-bridge choose --task "<标题>" --answers "1" \| --skip` |
