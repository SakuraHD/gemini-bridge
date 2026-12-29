#!/usr/bin/env python3
"""
gemini_api_bridge.py — Windows / 跨平台 Google AI Studio API 桥接工具
直接通过官方 google-genai SDK 调用 Gemini 生图/多模态能力并将成品落盘，
零浏览器依赖、最稳定，输出结构化 JSON。
"""

import argparse
import json
import os
import sys
import time
from pathlib import Path


def emit(data: dict, exit_code: int = 0) -> None:
    print(json.dumps(data, ensure_ascii=False, indent=2))
    sys.exit(exit_code)


def get_api_key(cli_key: str | None) -> str:
    key = cli_key or os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    if not key:
        emit(
            {
                "ok": False,
                "error": "missing_api_key",
                "message": "未检测到 GEMINI_API_KEY 环境变量。",
                "hint": "请前往 https://aistudio.google.com/apikey 获取 Key，并在 PowerShell 运行：setx GEMINI_API_KEY \"你的Key\"（重开终端生效）。",
            },
            1,
        )
    return key


def cmd_status(args):
    try:
        import google.genai  # type: ignore  # noqa: F401
        sdk_ok = True
    except Exception:
        sdk_ok = False

    has_key = bool(args.api_key or os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY"))
    ok = sdk_ok and has_key
    res = {
        "ok": ok,
        "mode": "api",
        "sdkInstalled": sdk_ok,
        "apiKeyConfigured": has_key,
    }
    if not sdk_ok:
        res["hint"] = "请运行 install.ps1 -Mode api 安装 google-genai 依赖。"
    elif not has_key:
        res["hint"] = "请设置环境变量 GEMINI_API_KEY（可在 https://aistudio.google.com/apikey 获取）。"
    emit(res, 0 if ok else 1)


def cmd_ask(args):
    try:
        from google import genai  # type: ignore
        from google.genai import types  # type: ignore
    except Exception as e:
        emit(
            {
                "ok": False,
                "error": "missing_sdk",
                "message": f"未安装 google-genai：{e}",
                "hint": "请运行 install.ps1 -Mode api 安装依赖。",
            },
            1,
        )

    api_key = get_api_key(args.api_key)
    if args.message_file:
        prompt = Path(args.message_file).read_text(encoding="utf-8").strip()
    elif args.message:
        prompt = args.message.strip()
    else:
        emit({"ok": False, "error": "invalid_args", "message": "请提供 --message 或 --message-file"}, 1)

    contents: list = [prompt]
    loaded_images: list[str] = []
    if args.image:
        try:
            from PIL import Image  # type: ignore
        except Exception as e:
            emit({"ok": False, "error": "missing_pillow", "message": f"读取参考图需要 pillow：{e}"}, 1)
        for img_path in args.image:
            p = Path(img_path).expanduser().resolve()
            if not p.is_file():
                emit({"ok": False, "error": "file_not_found", "message": f"参考图不存在：{p}"}, 1)
            contents.append(Image.open(p))
            loaded_images.append(str(p))

    client = genai.Client(api_key=api_key)
    config = types.GenerateContentConfig(response_modalities=["TEXT", "IMAGE"]) if args.image_output else None

    try:
        response = client.models.generate_content(
            model=args.model,
            contents=contents,
            config=config,
        )
    except Exception as e:
        emit({"ok": False, "error": "api_error", "message": str(e)}, 1)

    out_dir = Path(args.out_dir).expanduser().resolve()
    saved_files: list[str] = []
    texts: list[str] = []
    ts = int(time.time())
    img_idx = 0

    candidates = getattr(response, "candidates", None) or []
    for cand in candidates:
        content = getattr(cand, "content", None)
        parts = getattr(content, "parts", None) or []
        for part in parts:
            if getattr(part, "text", None):
                texts.append(part.text)
            inline = getattr(part, "inline_data", None)
            if inline and getattr(inline, "data", None):
                out_dir.mkdir(parents=True, exist_ok=True)
                img_idx += 1
                mime = (getattr(inline, "mime_type", None) or "image/png").lower()
                ext = ".png"
                if "jpeg" in mime or "jpg" in mime:
                    ext = ".jpg"
                elif "webp" in mime:
                    ext = ".webp"
                target = out_dir / f"gemini_api_{ts}_{img_idx}{ext}"
                target.write_bytes(inline.data)
                saved_files.append(str(target.resolve()))

    emit(
        {
            "ok": True,
            "mode": "api",
            "model": args.model,
            "referenceImages": loaded_images,
            "savedFiles": saved_files,
            "outDir": str(out_dir),
            "reply": "\n".join(texts).strip(),
        }
    )


def main():
    parser = argparse.ArgumentParser(description="gemini-bridge (Google AI Studio API 版)")
    parser.add_argument("--api-key", help="可选：直接传入 API Key（默认读取 GEMINI_API_KEY）")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status", help="检查 SDK 与 API Key 状态")
    p_status.set_defaults(func=cmd_status)

    p_ask = sub.add_parser("ask", help="调用 Gemini API 生图或对话并保存结果")
    p_ask.add_argument("--message", help="直接传入提示词文本")
    p_ask.add_argument("--message-file", help="从文本文件读取提示词")
    p_ask.add_argument("--image", action="append", help="参考图路径（可多次传入）")
    p_ask.add_argument("--out-dir", default="./gemini-output", help="生成图片保存目录")
    p_ask.add_argument("--model", default="gemini-2.5-flash-image", help="模型名（默认 gemini-2.5-flash-image）")
    p_ask.add_argument("--text-only", dest="image_output", action="store_false", default=True, help="仅输出文本，不请求生图")
    p_ask.set_defaults(func=cmd_ask)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
