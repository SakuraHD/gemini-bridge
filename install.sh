#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${GEMINI_BRIDGE_REPO:-https://github.com/SakuraHD/gemini-bridge.git}"
BIN_DIR="${GEMINI_BRIDGE_BIN_DIR:-$HOME/.local/bin}"
PRIMARY_SKILL_DIR="${GEMINI_BRIDGE_SKILL_DIR:-$HOME/.agents/skills/gemini}"
FORCE=0
SKIP_LINKS=0

usage() {
  cat <<'EOF'
gemini-bridge 一键安装脚本（macOS）

用法:
  bash install.sh [选项]

选项:
  --bin-dir <目录>     指定二进制安装目录（默认: ~/.local/bin）
  --skill-dir <目录>   指定主技能目录（默认: ~/.agents/skills/gemini）
  --no-symlinks        仅安装到主技能目录，不自动软链到 Claude/Codex/Gemini 客户端目录
  --force              强制覆盖已有同名非软链技能文件
  -h, --help           显示此帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin-dir)
      BIN_DIR="$2"
      shift 2
      ;;
    --skill-dir)
      PRIMARY_SKILL_DIR="$2"
      shift 2
      ;;
    --no-symlinks)
      SKIP_LINKS=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "❌ 未知参数: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# 1. 系统检查
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "❌ gemini-bridge 基于 macOS 原生辅助功能接口（AXUIElement），仅支持 macOS 桌面版 Gemini.app。" >&2
  echo "💡 如果你在 Windows / Linux 上使用，请改用网页版 Playwright 或 Google AI Studio API 方案。" >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "❌ 未检测到 swiftc（Xcode Command Line Tools）。" >&2
  echo "👉 请先运行：xcode-select --install，安装完成后重新执行本脚本。" >&2
  exit 1
fi

# 2. 定位源码目录（支持本地运行与 curl | bash 远程运行）
TMP_DIR=""
cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/src/main.swift" && -f "$SCRIPT_DIR/skills/gemini/SKILL.md" ]]; then
  SRC_ROOT="$SCRIPT_DIR"
else
  if ! command -v git >/dev/null 2>&1; then
    echo "❌ 远程安装需要 git，请先安装 git 或手动下载仓库后执行 bash install.sh。" >&2
    exit 1
  fi
  TMP_DIR="$(mktemp -d)"
  echo "📦 正在拉取 gemini-bridge 仓库..."
  git clone --depth 1 "$REPO_URL" "$TMP_DIR/repo" >/dev/null 2>&1
  SRC_ROOT="$TMP_DIR/repo"
fi

# 3. 编译并安装二进制
mkdir -p "$BIN_DIR"
BIN_PATH="$BIN_DIR/gemini-bridge"
echo "🔨 正在为当前 Mac ($(uname -m)) 编译 gemini-bridge..."
swiftc -O "$SRC_ROOT/src/main.swift" -o "$BIN_PATH"
chmod +x "$BIN_PATH"
echo "✅ 已安装二进制: $BIN_PATH"

# 4. 安装主技能文件
mkdir -p "$PRIMARY_SKILL_DIR"
cp "$SRC_ROOT/skills/gemini/SKILL.md" "$PRIMARY_SKILL_DIR/SKILL.md"
echo "✅ 已安装技能文件: $PRIMARY_SKILL_DIR/SKILL.md"

# 5. 自动软链到已安装的常见 AI 客户端技能目录
link_skill() {
  local parent_dir="$1"
  local skills_root="$2"
  local target="$skills_root/gemini"

  [[ -d "$parent_dir" ]] || return 0
  mkdir -p "$skills_root"

  if [[ "$target" == "$PRIMARY_SKILL_DIR" ]]; then
    return 0
  fi

  if [[ -L "$target" ]]; then
    ln -sfn "$PRIMARY_SKILL_DIR" "$target"
    echo "🔗 已更新软链: $target -> $PRIMARY_SKILL_DIR"
  elif [[ -e "$target" ]]; then
    if [[ "$FORCE" -eq 1 ]]; then
      rm -rf "$target"
      ln -s "$PRIMARY_SKILL_DIR" "$target"
      echo "🔗 已覆盖并创建软链: $target -> $PRIMARY_SKILL_DIR"
    else
      echo "⚠️  跳过 $target（已存在非软链目录，如需覆盖请加 --force）"
    fi
  else
    ln -s "$PRIMARY_SKILL_DIR" "$target"
    echo "🔗 已创建软链: $target -> $PRIMARY_SKILL_DIR"
  fi
}

if [[ "$SKIP_LINKS" -eq 0 ]]; then
  link_skill "$HOME/.claude" "$HOME/.claude/skills"
  link_skill "$HOME/.codex" "$HOME/.codex/skills"
  link_skill "$HOME/.gemini" "$HOME/.gemini/config/skills"
fi

# 6. 环境检查与收尾提示
echo ""
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  echo "💡 提示：$BIN_DIR 当前不在 PATH 中（/gemini 技能默认会直接调用绝对路径，不受影响）。"
  echo "   若希望在终端里直接敲 gemini-bridge，可将下面一行加入 ~/.zshrc："
  echo "   export PATH=\"$BIN_DIR:\$PATH\""
  echo ""
fi

if [[ ! -d "/Applications/Gemini.app" && ! -d "$HOME/Applications/Gemini.app" ]]; then
  echo "⚠️  未在 /Applications 检测到 Gemini.app，请确认已安装桌面版 Gemini.app。"
fi

echo "🔍 正在检测辅助功能权限与 Gemini.app 状态..."
if "$BIN_PATH" status >/dev/null 2>&1; then
  echo "🎉 检测通过！现在可以在 AI 客户端里直接输入 /gemini 使用了。"
else
  echo "ℹ️  首次使用请完成一次授权（仅需一次）："
  echo "   1. 打开桌面版 Gemini.app"
  echo "   2. 前往 macOS「系统设置 → 隐私与安全性 → 辅助功能」"
  echo "   3. 勾选允许你的终端 / AI 客户端（如 Terminal、iTerm、Claude、Codex、Antigravity 等）"
  echo "   4. 运行 $BIN_PATH status 验证"
fi
