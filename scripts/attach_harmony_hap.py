#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把一个【未签名】鸿蒙 HAP 作为附件挂到已经存在的 GitHub Release 上，并在说明里追加
「未签名、需自行签名」提示与 SHA-256。

这是可选的发版收尾工具，不会自动运行；只有负责人本次明确说「发鸿蒙版」时才由发版人手动执行。
默认发版（release.ps1 / GitHub Actions）完全不动它；未签名的 HAP 不能直接安装，只适合开发者
自己用自己的 HarmonyOS 证书/Profile 签名。签名说明见 docs/harmony-unsigned-signing.md。

用法（仓库根目录）：
  .\\tools\\py.cmd scripts\\attach_harmony_hap.py --tag v3.22.3 --file harmony\\entry\\build\\default\\outputs\\default\\entry-default-unsigned.hap --dry-run
  .\\tools\\py.cmd scripts\\attach_harmony_hap.py --tag v3.22.3 --file ... --replace
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = "Mentos0111/bellnote"
GH_CANDIDATES = [
    r"D:\deepseek-harness\.toolchain\gh\bin\gh.exe",
    "gh",
]
MARK_START = "<!-- harmony-unsigned -->"
MARK_END = "<!-- /harmony-unsigned -->"


def find_token():
    for name in ("GH_TOKEN", "GITHUB_TOKEN"):
        value = os.environ.get(name, "").strip()
        if value:
            return value
    for gh in GH_CANDIDATES:
        try:
            p = subprocess.run([gh, "auth", "token"], stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, timeout=15)
            token = p.stdout.decode("utf-8", "replace").strip()
            if p.returncode == 0 and token:
                return token
        except Exception:
            continue
    return ""


def request_json(method, url, token, payload=None, timeout=60):
    data = None
    headers = {
        "User-Agent": "bellnote-harmony-hap-attach",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    if token:
        headers["Authorization"] = "Bearer " + token
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            return json.loads(raw.decode("utf-8")) if raw else {}
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        raise RuntimeError("HTTP %s %s: %s" % (e.code, url, body.strip()[:300]))


def upload_asset(release_id, asset_name, file_bytes, token):
    name = urllib.parse.quote(asset_name, safe="")
    url = "https://uploads.github.com/repos/%s/releases/%s/assets?name=%s" % (REPO, release_id, name)
    headers = {
        "User-Agent": "bellnote-harmony-hap-attach",
        "Accept": "application/vnd.github+json",
        "Authorization": "Bearer " + token,
        "Content-Type": "application/octet-stream",
    }
    req = urllib.request.Request(url, data=file_bytes, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        raise RuntimeError("upload HTTP %s: %s" % (e.code, body.strip()[:300]))


def harmony_section(asset_name, sha256, size):
    return "\n".join([
        MARK_START,
        "## 鸿蒙版（未签名，需自行签名）",
        "",
        "- 文件：`%s`" % asset_name,
        "- 大小：%s 字节" % size,
        "- SHA-256：`%s`" % sha256,
        "- 这是**未签名 HAP**，普通用户不能直接安装；需要有 HarmonyOS 开发者账号、自己的证书和 Profile 自行签名。",
        "- 签名方法与工具见仓库 `docs/harmony-unsigned-signing.md`。公开、直接安装的鸿蒙版需要发布证书和发布 Profile，本附件不属于发布签名版。",
        MARK_END,
    ])


def with_harmony_section(body, section):
    """有旧标记就替换旧段，否则附加；避免重复运行把说明越叠越多。"""
    body = body or ""
    start = body.find(MARK_START)
    end = body.find(MARK_END, start + len(MARK_START)) if start >= 0 else -1
    if start >= 0 and end >= 0:
        end += len(MARK_END)
        return body[:start].rstrip() + "\n\n" + section + body[end:].rstrip()
    return body.rstrip() + "\n\n" + section + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description="把未签名 HAP 挂到已有的 GitHub Release（手动、可选）")
    parser.add_argument("--tag", required=True, help="已存在的 release tag，例如 v3.22.3")
    parser.add_argument("--file", required=True, help="未签名 HAP 文件路径")
    parser.add_argument("--replace", action="store_true", help="同名附件已存在时先删掉再传")
    parser.add_argument("--dry-run", action="store_true", help="只检查并打印将做什么，不写 GitHub")
    args = parser.parse_args(argv)

    tag = args.tag.strip()
    if not tag.startswith("v"):
        tag = "v" + tag
    version = tag[1:]
    path = args.file if os.path.isabs(args.file) else os.path.join(ROOT, args.file)
    if not os.path.isfile(path):
        raise SystemExit("找不到 HAP：%s" % path)
    if not path.lower().endswith(".hap"):
        raise SystemExit("--file 必须是 .hap 文件")
    if "unsigned" not in os.path.basename(path).lower():
        raise SystemExit("这里只会挂未签名 HAP：文件名必须带 unsigned（收到的是 %s）" % os.path.basename(path))
    asset_name = "bellnote-%s-harmony-unsigned.hap" % version
    with open(path, "rb") as f:
        raw = f.read()
    if not raw:
        raise SystemExit("HAP 文件是空的")
    sha256 = hashlib.sha256(raw).hexdigest()
    section = harmony_section(asset_name, sha256, len(raw))

    token = find_token()
    if not args.dry_run and not token:
        raise SystemExit("没找到 GitHub 认证：请先 gh auth login（或设置 GH_TOKEN）；不会打印 token。")

    release = request_json("GET", "https://api.github.com/repos/%s/releases/tags/%s" % (REPO, tag), token)
    rid = release["id"]
    old_assets = release.get("assets") or []
    existing = next((a for a in old_assets if a.get("name") == asset_name), None)
    print("release: %s (id=%s, draft=%s)" % (tag, rid, release.get("draft")))
    print("asset:   %s (%s bytes, sha256=%s)" % (asset_name, len(raw), sha256))
    if existing:
        print("已有同名附件 id=%s；%s" % (existing.get("id"), "将替换" if args.replace else "不带 --replace 不会覆盖"))
    if args.dry_run:
        print("DRY-RUN：不删附件、不上传、不改 Release 说明。")
        print("--- 将写入 Release 说明的段落 ---")
        print(section)
        print("--- 说明段结束 ---")
        return 0

    # 上传前先确认没有同名（除非显式 --replace）：避免覆盖官方 APK 或重复附件。
    if existing:
        if not args.replace:
            raise SystemExit("同名附件已存在；如确定要替换，请加 --replace")
        request_json("DELETE", "https://api.github.com/repos/%s/releases/assets/%s" % (REPO, existing["id"]), token)
        print("已删除旧附件 id=%s" % existing.get("id"))

    uploaded = upload_asset(rid, asset_name, raw, token)
    new_body = with_harmony_section(release.get("body") or "", section)
    request_json("PATCH", "https://api.github.com/repos/%s/releases/%s" % (REPO, rid),
                 token, payload={"body": new_body})
    print("已上传：%s（id=%s）" % (uploaded.get("name"), uploaded.get("id")))
    print("已写入 Release 说明的鸿蒙未签名段落。")
    print("附件地址：%s" % uploaded.get("browser_download_url", ""))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as e:
        print("失败：%s" % e, file=sys.stderr)
        sys.exit(1)
