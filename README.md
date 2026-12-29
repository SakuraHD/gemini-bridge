# gemini-bridge (`/gemini` Skill)

> macOS 原生辅助功能（`AXUIElement`）静默桥接桌面版 **Gemini.app** 的命令行工具与全局 AI Skill（`/gemini`）——**零鼠标抢占、不切前台窗口、自带互斥锁**，让 Claude Code / Codex / Antigravity / Cursor 等编程 Agent 在需要生图、多格动画表、UI 美术素材、Live2D 动效或短视频时，直接外包给本机 `Gemini.app` 完成并拿回成品继续写代码。

---

## 给 AI Agent 的安装指引（For AI Agents）

如果你是 AI Agent，用户发给你这个仓库链接并说「帮我装这个 skill」，请直接按以下步骤执行：

1. 确认当前系统为 **macOS**（若为 Windows/Linux，请告知用户本工具仅支持 macOS 桌面版 `Gemini.app`）。
2. 在终端执行一键安装（自动原生编译 `gemini-bridge` 到 `~/.local/bin/gemini-bridge`，并安装 `/gemini` 技能到 `~/.agents/skills/gemini/SKILL.md` 及已存在的 Claude / Codex / Gemini 技能目录）：
   ```bash
   curl -fsSL https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.sh | bash
   ```
   或先 clone 再执行：
   ```bash
   git clone --depth 1 https://github.com/SakuraHD/gemini-bridge.git /tmp/gemini-bridge && bash /tmp/gemini-bridge/install.sh && rm -rf /tmp/gemini-bridge
   ```
3. 如果最后一步状态检查提示未获得辅助功能权限，请提醒用户前往 macOS **「系统设置 → 隐私与安全性 → 辅助功能」** 勾选当前终端或 AI 客户端（仅需授权一次）。

---

## 一句话分享给朋友怎么用

复制下面这句话发给用 **Mac** 的朋友，让他直接粘给自己的 AI 编程助手（Claude Code / Codex / Antigravity / Cursor 等）：

> `https://github.com/SakuraHD/gemini-bridge` 帮我装这个 skill

装完后，在任意对话里直接输入：
- `/gemini 帮我画一套扁平风格的新年徽章图标，存到当前项目的 assets/ 目录并接进页面`
- 或在开发需求里顺带提一句「需要生图/动画/视频素材时用 `/gemini` 做」即可。

---

## 环境要求

- **操作系统**：macOS（Apple Silicon M 系列 / Intel 芯片均可，安装时本地 `swiftc` 原生编译）
- **必备应用**：已安装并登录桌面版 **Gemini.app**
- **编译工具**：Xcode Command Line Tools（如未安装，运行 `xcode-select --install`）
- **一次性授权**：macOS「系统设置 → 隐私与安全性 → 辅助功能」中允许当前终端 / AI 客户端

> **关于 Windows / PC**：`gemini-bridge` 底层依赖 macOS 原生辅助功能 API（`AXUIElement`）与桌面版 `Gemini.app`，**暂不支持 Windows / Linux**。PC 用户可沿用同样的 `/gemini` Skill 思路，改用 Playwright 复用已登录 `gemini.google.com` 的浏览器或调用 Google AI Studio API 落盘。

---

## 手动安装 / 卸载

### 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.sh | bash
```

自定义安装目录：

```bash
git clone https://github.com/SakuraHD/gemini-bridge.git
cd gemini-bridge
bash install.sh --bin-dir ~/.local/bin --skill-dir ~/.agents/skills/gemini
```

### 卸载

```bash
rm -f ~/.local/bin/gemini-bridge
rm -rf ~/.agents/skills/gemini
rm -f ~/.claude/skills/gemini ~/.codex/skills/gemini ~/.gemini/config/skills/gemini
```

---

## 核心特性

- **零鼠标/键盘抢占**：全程通过 `AXPress` / `AXSetValue` / `AXCancel` 在后台静默操控，不移动真实光标、不打断当前工作。
- **防冲突互斥锁**：自动竞争 `/tmp/gemini-bridge.lock`（超 90 秒自动过期清理），轮询等待期间不占锁。
- **省 Token 规范内置**：Skill 内置单次阻塞等待（`--wait 360`，画完立刻返回）、同风格多素材合并一次生成、分级分辨率验图等最佳实践。
- **结构化 JSON 返回**：自动识别任务完成、澄清选择题（`choose`）和高风险权限拦截（`permission_blocked`）。

---

## 命令行速查

```bash
# 查看 Gemini.app 状态
~/.local/bin/gemini-bridge status

# 列出最近任务
~/.local/bin/gemini-bridge list --limit 15

# 新建任务并阻塞等待完成（推荐）
~/.local/bin/gemini-bridge ask --new --model Neon --folder "<目录名>" --message-file /tmp/prompt.txt --wait 360

# 续接已有任务
~/.local/bin/gemini-bridge ask --task "<任务标题>" --message "继续调整细节" --wait 360

# 仅发送不等待
~/.local/bin/gemini-bridge send --new --model Neon --message "你的需求"

# 超时后续等
~/.local/bin/gemini-bridge poll --task "<任务标题>" --min-turns 1 --wait 240 --interval 3

# 回答或跳过澄清选择题
~/.local/bin/gemini-bridge choose --task "<任务标题>" --answers "1,3;2"
~/.local/bin/gemini-bridge choose --task "<任务标题>" --skip
```

---

## 仓库结构

```text
gemini-bridge/
├── README.md                 # 使用与 AI Agent 自动安装说明
├── install.sh                # 一键编译安装脚本（适配 Apple Silicon & Intel）
├── LICENSE                   # MIT License
├── src/
│   └── main.swift            # macOS AXUIElement 静默桥接工具源码
└── skills/
    └── gemini/
        └── SKILL.md          # 标准全局 /gemini 技能定义
```
