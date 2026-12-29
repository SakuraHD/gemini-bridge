<#
.SYNOPSIS
  gemini-bridge Windows 一键安装脚本（支持网页版 Playwright 复用订阅 & Google AI Studio API）
.DESCRIPTION
  在 Windows 上自动创建独立 Python 虚拟环境、安装依赖、部署 gemini-bridge.cmd / gemini-bridge-api.cmd，
  并将 Windows 版 /gemini SKILL.md 安装到全局技能目录（.agents / .claude / .codex / .gemini）。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -Mode web
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -Mode api
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -Mode both
#>

[CmdletBinding()]
param(
  [ValidateSet("web", "api", "both")]
  [string]$Mode = "web",

  [string]$BinDir = "$env:USERPROFILE\.local\bin",
  [string]$HomeDir = "$env:USERPROFILE\.gemini-bridge",
  [string]$SkillDir = "$env:USERPROFILE\.agents\skills\gemini",
  [string]$RepoUrl = "https://github.com/SakuraHD/gemini-bridge.git",
  [switch]$NoExtraCopies
)

$ErrorActionPreference = "Stop"

function Write-Info($msg) { Write-Host $msg -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host $msg -ForegroundColor Green }
function Write-Warn($msg) { Write-Host $msg -ForegroundColor Yellow }

# 1. 检测 Python 3
function Find-Python {
  foreach ($cand in @("python", "python3", "py")) {
    $cmd = Get-Command $cand -ErrorAction SilentlyContinue
    if ($cmd) {
      try {
        if ($cand -eq "py") {
          $ver = & py -3 --version 2>&1
          if ($LASTEXITCODE -eq 0) { return @("py", "-3") }
        } else {
          $ver = & $cand --version 2>&1
          if ($LASTEXITCODE -eq 0 -and $ver -match "Python 3\.") { return @($cand) }
        }
      } catch {}
    }
  }
  return $null
}

$pyCmd = Find-Python
if (-not $pyCmd) {
  Write-Host "❌ 未检测到 Python 3。" -ForegroundColor Red
  Write-Host "👉 请先安装 Python 3（例如运行：winget install -e --id Python.Python.3.12），装完重开终端后再运行本脚本。" -ForegroundColor Yellow
  exit 1
}
Write-Ok "✅ 检测到 Python: $($pyCmd -join ' ')"

# 2. 定位源码（支持本地运行与 irm ... | iex 远程运行）
$tempDir = $null
$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { "" }

if ($scriptRoot -and (Test-Path (Join-Path $scriptRoot "windows\gemini_web_bridge.py")) -and (Test-Path (Join-Path $scriptRoot "windows\SKILL.md"))) {
  $srcRoot = $scriptRoot
} else {
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if (-not $gitCmd) {
    Write-Host "❌ 远程安装需要 git，请先安装 Git（winget install -e --id Git.Git）或手动下载仓库压缩包后运行 install.ps1。" -ForegroundColor Red
    exit 1
  }
  $tempDir = Join-Path $env:TEMP ("gemini-bridge-install-" + [guid]::NewGuid().ToString("N"))
  Write-Info "📦 正在拉取 gemini-bridge 仓库..."
  & git clone --depth 1 $RepoUrl $tempDir | Out-Null
  $srcRoot = $tempDir
}

try {
  # 3. 创建独立虚拟环境与工作目录
  New-Item -ItemType Directory -Force -Path $HomeDir | Out-Null
  New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
  $venvDir = Join-Path $HomeDir "venv"
  $venvPython = Join-Path $venvDir "Scripts\python.exe"

  if (-not (Test-Path $venvPython)) {
    Write-Info "🐍 正在创建独立虚拟环境: $venvDir ..."
    if ($pyCmd.Count -gt 1) {
      & $pyCmd[0] $pyCmd[1] -m venv $venvDir
    } else {
      & $pyCmd[0] -m venv $venvDir
    }
  }

  Write-Info "⬆️  正在升级 pip..."
  & $venvPython -m pip install --upgrade pip --quiet

  # 4. 复制桥接脚本并按模式安装依赖
  Copy-Item (Join-Path $srcRoot "windows\gemini_web_bridge.py") (Join-Path $HomeDir "gemini_web_bridge.py") -Force
  Copy-Item (Join-Path $srcRoot "windows\gemini_api_bridge.py") (Join-Path $HomeDir "gemini_api_bridge.py") -Force

  if ($Mode -eq "web" -or $Mode -eq "both") {
    Write-Info "📦 正在安装 Playwright 依赖（网页版 Gemini 模式）..."
    & $venvPython -m pip install --upgrade playwright --quiet
    Write-Info "🌐 正在确保 Chromium 浏览器内核可用（如本机已装 Chrome 会优先复用 Chrome）..."
    & $venvPython -m playwright install chromium

    $webWrapper = @"
@echo off
"$venvPython" "$HomeDir\gemini_web_bridge.py" %*
"@
    Set-Content -Path (Join-Path $BinDir "gemini-bridge.cmd") -Value $webWrapper -Encoding ASCII
    Write-Ok "✅ 已安装命令: $(Join-Path $BinDir 'gemini-bridge.cmd') (网页版模式)"
  }

  if ($Mode -eq "api" -or $Mode -eq "both") {
    Write-Info "📦 正在安装 google-genai 与 pillow（Google AI Studio API 模式）..."
    & $venvPython -m pip install --upgrade google-genai pillow --quiet

    $apiWrapper = @"
@echo off
"$venvPython" "$HomeDir\gemini_api_bridge.py" %*
"@
    Set-Content -Path (Join-Path $BinDir "gemini-bridge-api.cmd") -Value $apiWrapper -Encoding ASCII
    if ($Mode -eq "api") {
      Set-Content -Path (Join-Path $BinDir "gemini-bridge.cmd") -Value $apiWrapper -Encoding ASCII
      Write-Ok "✅ 已安装命令: $(Join-Path $BinDir 'gemini-bridge.cmd') (API 模式)"
    } else {
      Write-Ok "✅ 已安装命令: $(Join-Path $BinDir 'gemini-bridge-api.cmd') (API 模式)"
    }
  }

  # 5. 安装 Windows 版 /gemini SKILL.md 并同步到已存在的客户端技能目录
  New-Item -ItemType Directory -Force -Path $SkillDir | Out-Null
  $skillSrc = Join-Path $srcRoot "windows\SKILL.md"
  Copy-Item $skillSrc (Join-Path $SkillDir "SKILL.md") -Force
  Write-Ok "✅ 已安装技能文件: $(Join-Path $SkillDir 'SKILL.md')"

  if (-not $NoExtraCopies) {
    $targets = @(
      @{ Parent = "$env:USERPROFILE\.claude"; Dir = "$env:USERPROFILE\.claude\skills\gemini" },
      @{ Parent = "$env:USERPROFILE\.codex";  Dir = "$env:USERPROFILE\.codex\skills\gemini" },
      @{ Parent = "$env:USERPROFILE\.gemini"; Dir = "$env:USERPROFILE\.gemini\config\skills\gemini" }
    )
    foreach ($t in $targets) {
      if ((Test-Path $t.Parent) -and ($t.Dir -ne $SkillDir)) {
        New-Item -ItemType Directory -Force -Path $t.Dir | Out-Null
        Copy-Item $skillSrc (Join-Path $t.Dir "SKILL.md") -Force
        Write-Ok "🔗 已同步技能到: $(Join-Path $t.Dir 'SKILL.md')"
      }
    }
  }

  # 6. 自动将 BinDir 加入当前用户的 PATH（若尚未加入）
  $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
  if (-not $userPath) { $userPath = "" }
  $pathEntries = $userPath.Split(";") | Where-Object { $_ -ne "" }
  if ($pathEntries -notcontains $BinDir) {
    $newPath = if ($userPath) { "$userPath;$BinDir" } else { $BinDir }
    [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
    Write-Ok "✅ 已将 $BinDir 加入用户 PATH（新开终端生效）"
  }

  # 7. 收尾与一次性配置提示
  Write-Host ""
  Write-Ok "🎉 Windows 版 gemini-bridge 与 /gemini 技能安装完成！（当前模式：$Mode）"
  Write-Host ""
  if ($Mode -eq "web" -or $Mode -eq "both") {
    Write-Warn "👉 【网页版模式 · 仅需一步】请运行以下命令登录一次 Google 账号（登录态会自动保存）："
    Write-Host "   & `"$BinDir\gemini-bridge.cmd`" login"
  }
  if ($Mode -eq "api" -or $Mode -eq "both") {
    Write-Warn "👉 【API 模式 · 仅需一步】请前往 https://aistudio.google.com/apikey 获取 Key 并设置环境变量："
    Write-Host "   setx GEMINI_API_KEY `"你的Key`""
  }
  Write-Host ""
  Write-Info "配置完成后，在 AI 编程工具里直接输入 /gemini 即可使用！"
}
finally {
  if ($tempDir -and (Test-Path $tempDir)) {
    Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
  }
}
