#!/usr/bin/env python3
"""
gemini_web_bridge.py — Windows / 跨平台网页版 Gemini (gemini.google.com) 自动化桥接工具
通过 Playwright 持久化浏览器配置（或接管已有 Chrome CDP 端口）复用 Google 订阅额度，
支持文本对话、上传参考图、生图并自动下载成品到本地目录，输出结构化 JSON。
"""

import argparse
import base64
import json
import os
import sys
import time
from pathlib import Path

GEMINI_URL = "https://gemini.google.com/app"
DEFAULT_PROFILE_DIR = Path.home() / ".gemini-bridge" / "chrome-profile"


def emit(data: dict, exit_code: int = 0) -> None:
    print(json.dumps(data, ensure_ascii=False, indent=2))
    sys.exit(exit_code)


def import_playwright():
    try:
        from playwright.sync_api import sync_playwright  # type: ignore
        return sync_playwright
    except Exception as e:
        emit(
            {
                "ok": False,
                "error": "missing_playwright",
                "message": f"未安装 playwright：{e}",
                "hint": "请重新运行 install.ps1 -Mode web 安装依赖。",
            },
            1,
        )


def open_context(p, profile_dir: Path, headless: bool, cdp_url: str | None):
    if cdp_url:
        browser = p.chromium.connect_over_cdp(cdp_url)
        ctx = browser.contexts[0] if browser.contexts else browser.new_context()
        return browser, ctx, True

    profile_dir.mkdir(parents=True, exist_ok=True)
    launch_args = [
        "--disable-blink-features=AutomationControlled",
        "--no-first-run",
        "--no-default-browser-check",
    ]
    # 优先复用本机 Chrome（更不易触发风控），未安装则回退 Playwright 内置 Chromium
    for channel in ("chrome", "msedge", None):
        try:
            kwargs = {
                "user_data_dir": str(profile_dir),
                "headless": headless,
                "args": launch_args,
                "viewport": {"width": 1366, "height": 900},
            }
            if channel:
                kwargs["channel"] = channel
            ctx = p.chromium.launch_persistent_context(**kwargs)
            return None, ctx, False
        except Exception:
            if channel is None:
                raise
    raise RuntimeError("无法启动浏览器")


def is_login_required(page) -> bool:
    url = (page.url or "").lower()
    if "accounts.google.com" in url or "servicelogin" in url:
        return True
    try:
        sign_in = page.locator("a:has-text('Sign in'), a:has-text('登录'), button:has-text('Sign in'), button:has-text('登录')")
        if sign_in.count() > 0 and sign_in.first.is_visible():
            # 确认输入框不存在，避免误判
            box = find_input_box(page, timeout_ms=1500)
            if box is None:
                return True
    except Exception:
        pass
    return False


def find_input_box(page, timeout_ms: int = 15000):
    selectors = [
        "rich-textarea div[contenteditable='true']",
        "div[contenteditable='true'][role='textbox']",
        "div[contenteditable='true'][aria-label]",
        "div[contenteditable='true']",
        "textarea",
    ]
    deadline = time.time() + timeout_ms / 1000.0
    while time.time() < deadline:
        for sel in selectors:
            loc = page.locator(sel)
            try:
                if loc.count() > 0 and loc.first.is_visible():
                    return loc.first
            except Exception:
                continue
        time.sleep(0.3)
    return None


def is_generating(page) -> bool:
    stop_selectors = [
        "button[aria-label*='Stop']",
        "button[aria-label*='停止']",
        "button[mattooltip*='Stop']",
        "button[mattooltip*='停止']",
    ]
    for sel in stop_selectors:
        try:
            loc = page.locator(sel)
            if loc.count() > 0 and loc.first.is_visible():
                return True
        except Exception:
            continue
    return False


def collect_response_snapshot(page) -> tuple[str, list[str]]:
    """获取当前页面最新一条模型回复的文本与图片 URL 列表。"""
    js = r"""
    () => {
      const candidates = Array.from(document.querySelectorAll(
        'model-response, message-content, [data-test-id="model-response"], .model-response-text'
      ));
      const root = candidates.length ? candidates[candidates.length - 1] : document.body;
      const text = (root.innerText || '').trim();
      const imgs = Array.from(root.querySelectorAll('img'))
        .filter(img => {
          const w = img.naturalWidth || img.width || 0;
          const h = img.naturalHeight || img.height || 0;
          const src = img.src || '';
          return src && (w >= 180 || h >= 180) && !src.includes('avatar') && !src.includes('googleusercontent.com/a/');
        })
        .map(img => img.src);
      return { text, imgs: Array.from(new Set(imgs)) };
    }
    """
    try:
        res = page.evaluate(js)
        return res.get("text", ""), res.get("imgs", [])
    except Exception:
        return "", []


def download_images_in_page(page, img_urls: list[str], out_dir: Path) -> list[str]:
    out_dir.mkdir(parents=True, exist_ok=True)
    saved: list[str] = []
    ts = int(time.time())
    for idx, url in enumerate(img_urls, start=1):
        try:
            b64_and_mime = page.evaluate(
                """async (u) => {
                  const r = await fetch(u);
                  if (!r.ok) throw new Error('HTTP ' + r.status);
                  const blob = await r.blob();
                  return await new Promise((resolve, reject) => {
                    const reader = new FileReader();
                    reader.onloadend = () => resolve({ dataUrl: reader.result, mime: blob.type || 'image/png' });
                    reader.onerror = reject;
                    reader.readAsDataURL(blob);
                  });
                }""",
                url,
            )
            data_url = b64_and_mime.get("dataUrl", "")
            mime = (b64_and_mime.get("mime") or "image/png").lower()
            ext = ".png"
            if "jpeg" in mime or "jpg" in mime:
                ext = ".jpg"
            elif "webp" in mime:
                ext = ".webp"
            if "," in data_url:
                raw = base64.b64decode(data_url.split(",", 1)[1])
                target = out_dir / f"gemini_{ts}_{idx}{ext}"
                target.write_bytes(raw)
                saved.append(str(target.resolve()))
        except Exception:
            continue
    return saved


def upload_images(page, image_paths: list[str]) -> list[str]:
    uploaded = []
    if not image_paths:
        return uploaded
    resolved = [str(Path(p).expanduser().resolve()) for p in image_paths]
    for p in resolved:
        if not Path(p).is_file():
            raise FileNotFoundError(f"参考图不存在：{p}")

    # 尝试直接定位页面中的 file input；若隐藏则先点上传按钮
    file_input = page.locator("input[type='file']")
    if file_input.count() == 0:
        upload_btns = [
            "button[aria-label*='Upload']",
            "button[aria-label*='上传']",
            "button[aria-label*='Add files']",
            "button[aria-label*='添加文件']",
            "button[mattooltip*='Upload']",
            "button[mattooltip*='上传']",
        ]
        for sel in upload_btns:
            btn = page.locator(sel)
            if btn.count() > 0 and btn.first.is_visible():
                try:
                    with page.expect_file_chooser(timeout=4000) as fc_info:
                        btn.first.click()
                    fc_info.value.set_files(resolved)
                    time.sleep(2.0)
                    return resolved
                except Exception:
                    btn.first.click()
                    time.sleep(0.8)
                    break

    file_input = page.locator("input[type='file']")
    if file_input.count() > 0:
        file_input.first.set_input_files(resolved)
        time.sleep(2.0)
        return resolved

    raise RuntimeError("未在网页版 Gemini 找到文件上传控件，请确认页面已完整加载。")


def cmd_status(args):
    sync_playwright = import_playwright()
    profile_dir = Path(args.profile_dir).expanduser()
    exists = profile_dir.exists() and any(profile_dir.iterdir())
    result = {
        "ok": True,
        "mode": "web",
        "profileDir": str(profile_dir),
        "profileInitialized": exists,
        "cdpUrl": args.cdp_url,
    }
    if not args.check_login:
        emit(result)

    with sync_playwright() as p:
        browser, ctx, is_cdp = open_context(p, profile_dir, headless=True, cdp_url=args.cdp_url)
        try:
            page = ctx.pages[0] if ctx.pages else ctx.new_page()
            page.goto(GEMINI_URL, wait_until="domcontentloaded", timeout=30000)
            time.sleep(2.5)
            logged_in = not is_login_required(page)
            result["loggedIn"] = logged_in
            result["url"] = page.url
            if not logged_in:
                result["ok"] = False
                result["hint"] = "请先运行 gemini-bridge login 登录一次 Google 账号。"
        finally:
            if not is_cdp:
                ctx.close()
            elif browser:
                browser.close()
    emit(result, 0 if result["ok"] else 1)


def cmd_login(args):
    sync_playwright = import_playwright()
    profile_dir = Path(args.profile_dir).expanduser()
    with sync_playwright() as p:
        browser, ctx, is_cdp = open_context(p, profile_dir, headless=False, cdp_url=args.cdp_url)
        try:
            page = ctx.pages[0] if ctx.pages else ctx.new_page()
            page.goto(GEMINI_URL, wait_until="domcontentloaded", timeout=60000)
            print("请在弹出的浏览器窗口中登录 Google 账号并进入 Gemini 对话界面，登录成功后脚本会自动保存状态并退出...", file=sys.stderr)
            deadline = time.time() + args.timeout
            while time.time() < deadline:
                if not is_login_required(page) and find_input_box(page, timeout_ms=1000) is not None:
                    time.sleep(2.0)
                    emit(
                        {
                            "ok": True,
                            "status": "logged_in",
                            "profileDir": str(profile_dir),
                            "message": "登录成功！登录态已持久化保存，之后可以直接使用 /gemini。",
                        }
                    )
                time.sleep(1.5)
            emit({"ok": False, "error": "login_timeout", "message": "等待登录超时，请重试。"}, 1)
        finally:
            if not is_cdp:
                ctx.close()
            elif browser:
                browser.close()


def cmd_ask(args):
    sync_playwright = import_playwright()
    if args.message_file:
        prompt = Path(args.message_file).read_text(encoding="utf-8").strip()
    elif args.message:
        prompt = args.message.strip()
    else:
        emit({"ok": False, "error": "invalid_args", "message": "请提供 --message 或 --message-file"}, 1)

    profile_dir = Path(args.profile_dir).expanduser()
    out_dir = Path(args.out_dir).expanduser().resolve()

    with sync_playwright() as p:
        browser, ctx, is_cdp = open_context(p, profile_dir, headless=args.headless, cdp_url=args.cdp_url)
        try:
            page = ctx.new_page() if is_cdp else (ctx.pages[0] if ctx.pages else ctx.new_page())
            page.goto(GEMINI_URL, wait_until="domcontentloaded", timeout=60000)
            time.sleep(2.5)

            if is_login_required(page):
                emit(
                    {
                        "ok": False,
                        "error": "not_logged_in",
                        "message": "网页版 Gemini 尚未登录或登录态已过期。",
                        "hint": "请先在终端运行 `gemini-bridge login` 登录一次 Google 账号，再重试。",
                    },
                    1,
                )

            input_box = find_input_box(page, timeout_ms=20000)
            if input_box is None:
                emit(
                    {
                        "ok": False,
                        "error": "ui_not_found",
                        "message": "未找到 Gemini 输入框，页面可能处于验证/弹窗状态。",
                        "hint": "建议加 --no-headless 查看浏览器窗口，或重新运行 gemini-bridge login。",
                    },
                    1,
                )

            uploaded = upload_images(page, args.image or [])
            before_text, before_imgs = collect_response_snapshot(page)

            input_box.click()
            page.keyboard.insert_text(prompt)
            time.sleep(0.5)

            # 尝试点击发送按钮，失败则按 Enter
            sent = False
            for sel in (
                "button[aria-label*='Send']",
                "button[aria-label*='发送']",
                "button.send-button",
            ):
                btn = page.locator(sel)
                if btn.count() > 0 and btn.first.is_visible():
                    btn.first.click()
                    sent = True
                    break
            if not sent:
                page.keyboard.press("Enter")

            # 等待开始生成并完成稳定
            deadline = time.time() + args.wait
            started = False
            last_text = before_text
            last_imgs = before_imgs
            stable_rounds = 0

            while time.time() < deadline:
                time.sleep(args.interval)
                gen = is_generating(page)
                cur_text, cur_imgs = collect_response_snapshot(page)
                changed = (cur_text != before_text) or (set(cur_imgs) != set(before_imgs))
                if gen or changed:
                    started = True

                if started and not gen:
                    if cur_text == last_text and cur_imgs == last_imgs:
                        stable_rounds += 1
                        if stable_rounds >= 2:
                            break
                    else:
                        stable_rounds = 0
                else:
                    stable_rounds = 0
                last_text, last_imgs = cur_text, cur_imgs

            new_imgs = [u for u in last_imgs if u not in set(before_imgs)]
            saved_files = download_images_in_page(page, new_imgs, out_dir) if new_imgs else []

            still_gen = is_generating(page)
            status = "completed" if (started and not still_gen) else ("running" if still_gen else "timeout")
            emit(
                {
                    "ok": True,
                    "mode": "web",
                    "status": status,
                    "uploadedImages": uploaded,
                    "savedFiles": saved_files,
                    "outDir": str(out_dir),
                    "reply": last_text,
                }
            )
        finally:
            if is_cdp:
                try:
                    page.close()
                except Exception:
                    pass
                if browser:
                    browser.close()
            else:
                ctx.close()


def main():
    parser = argparse.ArgumentParser(description="gemini-bridge (Windows/Web Playwright 版)")
    parser.add_argument("--profile-dir", default=str(DEFAULT_PROFILE_DIR), help="浏览器持久化配置目录")
    parser.add_argument("--cdp-url", default=os.environ.get("GEMINI_CDP_URL"), help="可选：复用已有 Chrome 调试地址，如 http://127.0.0.1:9222")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status", help="检查桥接环境与登录态")
    p_status.add_argument("--check-login", action="store_true", help="打开无头页面校验是否已登录")
    p_status.set_defaults(func=cmd_status)

    p_login = sub.add_parser("login", help="打开浏览器完成一次 Google 登录并持久化保存")
    p_login.add_argument("--timeout", type=int, default=300, help="最长等待登录秒数（默认 300）")
    p_login.set_defaults(func=cmd_login)

    p_ask = sub.add_parser("ask", help="向网页版 Gemini 发起任务并等待完成")
    p_ask.add_argument("--message", help="直接传入提示词文本")
    p_ask.add_argument("--message-file", help="从文本文件读取提示词")
    p_ask.add_argument("--image", action="append", help="参考图路径（可多次传入）")
    p_ask.add_argument("--out-dir", default="./gemini-output", help="生成图片保存目录")
    p_ask.add_argument("--wait", type=int, default=360, help="最长等待秒数（默认 360）")
    p_ask.add_argument("--interval", type=float, default=3.0, help="状态检测间隔秒数（默认 3）")
    p_ask.add_argument("--headless", dest="headless", action="store_true", default=True, help="无头后台运行（默认）")
    p_ask.add_argument("--no-headless", dest="headless", action="store_false", help="显示浏览器窗口（便于排查）")
    p_ask.set_defaults(func=cmd_ask)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
