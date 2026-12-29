# gemini-bridge (`/gemini` Skill)

> 跨平台（**macOS & Windows**）全局 `/gemini` AI Skill 与桥接工具——让 Claude Code / Codex / Antigravity / Cursor 等编程 Agent 在需要生图、多格动画表、UI 美术素材、Live2D 动效、短视频或独立调研时，直接外包给 Gemini 完成并拿回本地成品继续写代码，大幅节省编程 Agent 额度。

- **macOS**：原生辅助功能（`AXUIElement`）静默驱动桌面版 **Gemini.app**——零鼠标抢占、不切前台窗口（即使触发原生菜单也自动还原原前台焦点）、自带互斥锁。
- **Windows / PC**：支持 **网页版 Gemini 复用订阅（Playwright 持久化登录态）** 与 **Google AI Studio API 直连** 两种模式，独立虚拟环境一键装好。

---

## 一句话分享给朋友（Mac / PC 通用）

复制下面这句话发给朋友（无论对方是 **Mac** 还是 **Windows PC**），让他直接粘给自己的 AI 编程助手（Claude Code / Codex / Antigravity / Cursor 等）：

> `https://github.com/SakuraHD/gemini-bridge` 帮我装这个 skill

---

## 给 AI Agent 的自动安装与配置指引（For AI Agents）

如果你是 AI Agent，用户发给你这个仓库链接并说「帮我装这个 skill」，**请先判断当前操作系统，然后严格按对应平台完成全部安装与配置**：

### 平台 A：当前系统是 macOS

1. **检查前置依赖**：确认本机有 `swiftc`（若无，提示用户运行 `xcode-select --install`）且已安装桌面版 `Gemini.app`。
2. **执行一键安装**（自动按本机芯片架构编译 `gemini-bridge` 到 `~/.local/bin/gemini-bridge`，并安装 `/gemini` 技能到 `~/.agents/skills/gemini/SKILL.md` 及已存在的 Claude / Codex / Gemini 目录）：
   ```bash
   curl -fsSL https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.sh | bash
   ```
   （或先 `git clone --depth 1 https://github.com/SakuraHD/gemini-bridge.git /tmp/gemini-bridge && bash /tmp/gemini-bridge/install.sh && rm -rf /tmp/gemini-bridge`）
3. **一次性系统授权**：若最后一步 `gemini-bridge status` 提示未获辅助功能权限，提醒用户前往 macOS **「系统设置 → 隐私与安全性 → 辅助功能」** 勾选当前终端 / AI 客户端（仅需一次），然后重新跑 `~/.local/bin/gemini-bridge status` 验收。

### 平台 B：当前系统是 Windows（PC）

1. **确定安装模式**（可先简短问用户，或默认先装网页版 `web`）：
   - **`web`（默认，复用 Gemini 网页版订阅额度）**：通过 Playwright 独立浏览器配置访问 `gemini.google.com`，自动上传参考图、等待生成并下载成品图片。
   - **`api`（纯后台最稳定）**：通过官方 `google-genai` SDK 直连 Google AI Studio API（需用户提供 `GEMINI_API_KEY`）。
   - **`both`**：两种同时装好，随时切换。
2. **检查并准备 Python 3 & Git**：
   - 检查 `python --version`（或 `py -3 --version`）和 `git --version`。
   - 如果缺 Python 3，可引导或直接运行 `winget install -e --id Python.Python.3.12`（装完刷新环境变量）；如果缺 Git，安装 `Git.Git` 或下载仓库 ZIP 后本地运行 `install.ps1`。
3. **执行一键安装**（会自动创建独立 venv `%USERPROFILE%\.gemini-bridge\venv`，不污染全局 Python；安装对应依赖、生成 `%USERPROFILE%\.local\bin\gemini-bridge.cmd`、加入用户 PATH，并把 Windows 版 `/gemini` 技能写入 `.agents` / `.claude` / `.codex` / `.gemini`）：
   ```powershell
   # 方式 1：clone 后按指定模式安装（推荐，支持 -Mode web / api / both）
   git clone --depth 1 https://github.com/SakuraHD/gemini-bridge.git "$env:TEMP\gemini-bridge"
   powershell -ExecutionPolicy Bypass -File "$env:TEMP\gemini-bridge\install.ps1" -Mode web
   Remove-Item -Recurse -Force "$env:TEMP\gemini-bridge"

   # 方式 2：默认网页版远程一键安装
   irm https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.ps1 | iex
   ```
4. **引导用户完成唯一一步登录 / 配 Key**：
   - 若安装了 **`web` 模式**：提醒用户运行一次登录命令，在弹出的浏览器里登录 Google 账号后自动保存登录态：
     ```powershell
     & "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" login
     ```
     登录完成后运行 `& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" status --check-login` 验收。
   - 若安装了 **`api` 模式**：提醒用户前往 `https://aistudio.google.com/apikey` 获取 Key，并运行：
     ```powershell
     setx GEMINI_API_KEY "用户的API_Key"
     ```
     配置完成后运行 `& "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" status` 验收。

---

## 日常怎么用

装好后，在任意项目的 AI 对话里直接输入：
- `/gemini 帮我画一套扁平风格的新年徽章图标，存到当前项目的 assets/ 目录并接进页面`
- 或者在开发需求里补一句「涉及生图/动画/素材时用 `/gemini` 做」即可。

---

## 手动安装与卸载

### macOS

```bash
# 安装
curl -fsSL https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.sh | bash

# 卸载
rm -f ~/.local/bin/gemini-bridge
rm -rf ~/.agents/skills/gemini
rm -f ~/.claude/skills/gemini ~/.codex/skills/gemini ~/.gemini/config/skills/gemini
```

### Windows (PowerShell)

```powershell
# 安装（可选 -Mode web / api / both）
git clone --depth 1 https://github.com/SakuraHD/gemini-bridge.git "$env:TEMP\gemini-bridge"
powershell -ExecutionPolicy Bypass -File "$env:TEMP\gemini-bridge\install.ps1" -Mode both

# 卸载
Remove-Item -Recurse -Force "$env:USERPROFILE\.gemini-bridge" -ErrorAction SilentlyContinue
Remove-Item -Force "$env:USERPROFILE\.local\bin\gemini-bridge.cmd","$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force "$env:USERPROFILE\.agents\skills\gemini","$env:USERPROFILE\.claude\skills\gemini","$env:USERPROFILE\.codex\skills\gemini","$env:USERPROFILE\.gemini\config\skills\gemini" -ErrorAction SilentlyContinue
```

---

## 命令行速查

### macOS（桌面版 Gemini.app 静默桥接）

```bash
~/.local/bin/gemini-bridge status
~/.local/bin/gemini-bridge list --limit 15
~/.local/bin/gemini-bridge ask --new --model Neon --message-file /tmp/prompt.txt --wait 360
~/.local/bin/gemini-bridge ask --task "<任务标题>" --message "继续调整细节" --wait 360
~/.local/bin/gemini-bridge poll --task "<任务标题>" --min-turns 1 --wait 240 --interval 3
~/.local/bin/gemini-bridge choose --task "<任务标题>" --answers "1,3;2"
```

### Windows（网页版 Playwright / Google AI Studio API）

```powershell
# 网页版（复用订阅）
& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" login
& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" status --check-login
& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" ask --message-file "$env:TEMP\prompt.txt" --image "C:\path\to\ref.png" --out-dir ".\assets" --wait 360

# API 版（Google AI Studio）
& "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" status
& "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" ask --message "画一枚金色新年徽章" --out-dir ".\assets" --model gemini-2.5-flash-image
```

---

## 仓库结构

```text
gemini-bridge/
├── README.md                     # 给 AI Agent 的 Mac + Windows 自动安装与配置指引
├── install.sh                    # macOS 一键编译安装脚本（Apple Silicon & Intel）
├── install.ps1                   # Windows 一键安装脚本（独立 venv + Playwright/API + /gemini 技能）
├── LICENSE                       # MIT License
├── src/
│   └── main.swift                # macOS 原生 AXUIElement 静默桥接工具源码
├── skills/
│   └── gemini/
│       └── SKILL.md              # macOS 标准全局 /gemini 技能定义
└── windows/
    ├── SKILL.md                  # Windows 专用全局 /gemini 技能定义
    ├── gemini_web_bridge.py      # Windows 网页版 Gemini 自动化桥接（Playwright）
    └── gemini_api_bridge.py      # Windows/跨平台 Google AI Studio API 桥接
```
