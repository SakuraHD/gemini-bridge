---
name: gemini
description: >-
  在 Windows / PC 上调用 Gemini（支持 Playwright 复用已登录网页版 Gemini 订阅额度，或 Google AI Studio API 直连）完成生图、多格动画表、UI 美术素材或独立调研，拿到本地成品后无缝继续当前开发任务。当用户输入 /gemini，或在任务开始或执行中途需要生成视觉素材、希望将独立重活交给 Gemini 节省编程额度时使用。
---

# `/gemini` — 在 Windows 上调用 Gemini 完成素材与独立任务

通过本机已安装的 `gemini-bridge`（位于 `%USERPROFILE%\.local\bin\gemini-bridge.cmd`，以及 API 版 `gemini-bridge-api.cmd`）把生图、美术素材、动画表或调研任务交给 Gemini，完成后自动把成品保存到项目目录并无缝继续写代码。

> **前置检查**：如果 `%USERPROFILE%\.local\bin\gemini-bridge.cmd` 不存在，请先在 PowerShell 运行一键安装脚本：
> ```powershell
> irm https://raw.githubusercontent.com/SakuraHD/gemini-bridge/main/install.ps1 | iex
> ```
> 若偏好走 Google AI Studio API Key（零浏览器依赖），使用 `-Mode api` 或 `-Mode both` 安装。

## 适用分工

- **交给 Gemini**：生图、UI 装饰/徽章/背景/图标、多格动画表（Sprite Sheet）、Live2D/动效素材、大段独立调研或初稿。
- **留在当前 Agent 本地做**：改代码、调布局样式、抠图/切帧批处理、将成品接入项目、编译测试、更新预览页。

## 省 Token 与效率铁律

1. **单次阻塞等待，严禁短间隔轮询**：调用 `ask` 时直接设置 `--wait 360`（完成后立刻返回，不会硬等）。禁止隔几秒反复查询。
2. **同画风/共享参考图合并一次发**：共享同一套参考图和画风的多张素材，尽量在同一次任务中生成并保存到同一 `--out-dir`。
3. **分级验收素材**：查看生成的图片时，中间抽查默认用低/中分辨率（`low` / `medium`）；仅最终总览或边缘精检时才用 `high`。

## 两种使用模式

### 模式 A：网页版 Gemini（复用个人订阅额度，默认）

适合已开通 Gemini 订阅、想复用网页版额度的场景。底层使用 Playwright 持久化独立浏览器配置（不干扰日常 Chrome，也不抢鼠标）。

1. **首次登录（仅需一次）**：
   ```powershell
   & "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" login
   ```
   用户只需在弹出的浏览器窗口登录一次 Google 账号，登录态会自动保存至 `%USERPROFILE%\.gemini-bridge\chrome-profile`。

2. **发起生图 / 任务并自动保存成品**：
   较长提示词建议先写入临时文件（如 `$env:TEMP\gemini-prompt.txt`）：
   ```powershell
   & "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" ask `
     --message-file "$env:TEMP\gemini-prompt.txt" `
     --image "C:\path\to\ref.png" `
     --out-dir ".\assets\gemini" `
     --wait 360
   ```
   - 没有参考图时省略 `--image`（支持传多个 `--image`）。
   - 如果返回 `not_logged_in`，提示用户重新运行 `gemini-bridge.cmd login` 登录一次即可。
   - 如遇页面弹窗或风控需要人工看一眼，可加 `--no-headless` 显示窗口。

### 模式 B：Google AI Studio API（最稳、纯后台零浏览器）

适合有 Google AI Studio API Key、追求纯后台稳定执行的场景（安装时选 `-Mode api` 或 `-Mode both`）。

1. **配置 Key（仅需一次）**：
   ```powershell
   setx GEMINI_API_KEY "你的_Google_AI_Studio_Key"
   ```
2. **发起生图 / 任务并自动保存成品**：
   ```powershell
   & "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" ask `
     --message-file "$env:TEMP\gemini-prompt.txt" `
     --image "C:\path\to\ref.png" `
     --out-dir ".\assets\gemini" `
     --model gemini-2.5-flash-image
   ```

## 验收并继续当前工作流

1. 读取命令返回的 JSON 中 `savedFiles` 列表，确认图片已落盘且非空。
2. 需要视觉核验时，先以 `low` / `medium` 分辨率抽查；仅最终成品或细节精检用 `high`。
3. 验收无误后，直接回到当前项目继续后续工作（抠图、切帧、接入代码、更新预览、跑测试等）。

## 命令速查

| 用途 | 命令 |
|---|---|
| 检查网页版环境状态 | `& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" status` |
| 首次登录网页版 Gemini | `& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" login` |
| 网页版发任务并存图 | `& "$env:USERPROFILE\.local\bin\gemini-bridge.cmd" ask --message "<文本>" --out-dir ".\assets" --wait 360` |
| 检查 API 版状态 | `& "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" status` |
| API 版发任务并存图 | `& "$env:USERPROFILE\.local\bin\gemini-bridge-api.cmd" ask --message "<文本>" --out-dir ".\assets"` |
