"""镜像校验：鸿蒙首页状态灯 + 运行体检补全的纯规则。

对齐：
  - Android data/StatusLines.kt（level / chipLabel / recent）
  - Android data/HealthCheck.kt（indicator / pending / visible / summary）
  - Android MainActivity.renderHealth / refreshHealthIfStale / showSyncDialog
  - Android service/HealthInspector.kt（云端模型 / 本地模型 / 自动补查 文案与状态）
  - Android ai/CloudModels.kt（inspect 文本视觉判断）、ai/LocalModels.kt（isReady）
  - 鸿蒙 data/HealthInspector.ets 的同名纯函数（**这是 Python 镜像，不是 ArkTS 单测**）

说明：
  - 鸿蒙 ntfy 在独立偏好文件 bellnote_ntfy，键是 ntfy_enabled / ntfy_topic / ntfy_last_at /
    ntfy_last_summary；跨文件读取失败（ntfy_ok=False）一律保守，不落到「同步正常」。
  - 鸿蒙没有消息记录、不写 ignored_notices：按空（ignored_count=0）处理。
  - 自动补查 OK 文案按鸿蒙实测周期下限 20 分钟写（Android 原文 15）。
"""
from datetime import datetime
from math import floor

OK, UNKNOWN, WARN, BAD = 0, 1, 2, 3
ACTION_NONE, ACTION_CALENDAR, ACTION_SETTINGS = "", "CALENDAR", "SETTINGS"
LEVEL_OK, LEVEL_WARN, LEVEL_IDLE = "OK", "WARN", "IDLE"

NTFY_ONLY_IDS = ("ntfy_poll", "battery", "autostart")
UNSUPPORTED_IDS = ("a11y", "battery", "autostart")

_passed = 0
_failed = 0


def ok(cond, name):
    global _passed, _failed
    if cond:
        _passed += 1
    else:
        _failed += 1
        print("FAIL:", name)


def item(item_id, label, status, detail, action=ACTION_NONE):
    return {"id": item_id, "label": label, "status": status, "detail": detail, "action": action}


def health_full_time(millis):
    d = datetime.fromtimestamp(millis / 1000.0)
    return d.strftime("%Y-%m-%d %H:%M")


def parse_ignored_count(raw):
    if raw.strip() == "":
        return 0
    n = 0
    for entry in raw.split("\u0001"):
        if len(entry.split("\u0002")) >= 3:
            n += 1
    return n


# ---------------- HealthCheck.visible / indicator / pending / summary ----------------

def visible(items, ntfy_on):
    out = []
    for it in items:
        if it["id"] in UNSUPPORTED_IDS:
            continue
        if it["id"] in NTFY_ONLY_IDS and not ntfy_on:
            continue
        out.append(it)
    return out


def filter_for_display(items, ntfy_ok, ntfy_on, add_unknown_when_unreadable):
    """镜像 HealthInspector.filterForDisplay（首页/体检展示过滤；ntfy 读失败不假装关着）。"""
    out = visible(items, ntfy_ok and ntfy_on)
    if not ntfy_ok and add_unknown_when_unreadable:
        out.append(item("ntfy_poll", "自动补查", UNKNOWN, "读取推送设置失败，暂时无法判定", ACTION_NONE))
    return out


def indicator(items):
    worst = None
    for it in items:
        if worst is None or it["status"] > worst["status"]:
            worst = it
    return worst


def pending(items):
    return [it for it in items if it["status"] >= WARN]


def health_chip_view(items):
    """Android MainActivity.renderHealth：返回 (label, dot)。dot=ok/warn/bad。"""
    worst = indicator(items)
    if worst is None:
        return ("检测中", "warn")
    if worst["status"] == OK:
        return ("状态正常", "ok")
    dot = "bad" if worst["status"] == BAD else "warn"
    return ("%d 项可优化" % len(pending(items)), dot)


# ---------------- StatusLines ----------------

def snapshot(harmony_ok=True, reconcile_at=0, reconcile_summary="", ignored_count=0,
             ntfy_ok=True, ntfy_enabled=False, ntfy_topic="", catch_at=0, catch_summary=""):
    return {
        "harmony_ok": harmony_ok,
        "reconcile_at": reconcile_at,
        "reconcile_summary": reconcile_summary,
        "ignored_count": ignored_count,
        "ntfy_ok": ntfy_ok,
        "ntfy_enabled": ntfy_enabled,
        "ntfy_topic": ntfy_topic,
        "catch_at": catch_at,
        "catch_summary": catch_summary,
    }


def sync_level(s):
    if not s["harmony_ok"]:
        return LEVEL_WARN
    if s["ignored_count"] > 0:
        return LEVEL_WARN
    if s["reconcile_at"] > 0 and s["reconcile_summary"] != "一致":
        return LEVEL_WARN
    if not s["ntfy_ok"]:
        # 读不到推送设置 ≠ 推送未开：给 WARN（状态未知）
        return LEVEL_WARN
    if not s["ntfy_enabled"] or s["ntfy_topic"].strip() == "":
        return LEVEL_IDLE
    return LEVEL_OK


def sync_chip_label(s):
    if not s["harmony_ok"]:
        return "状态读取失败"
    if s["ignored_count"] > 0:
        return "%d 条未写入" % s["ignored_count"]
    if s["reconcile_at"] > 0 and s["reconcile_summary"] != "一致":
        return "对账有差"
    if not s["ntfy_ok"]:
        return "推送状态未知"
    if not s["ntfy_enabled"]:
        return "推送未开"
    if s["ntfy_topic"].strip() == "":
        return "补查未开"
    return "同步正常"


def sync_recent_lines(s):
    lines = []
    if not s["harmony_ok"]:
        lines.append("对账：读取状态失败，暂时无法判定")
    elif s["reconcile_at"] > 0:
        lines.append("对账：%s（%s）" % (s["reconcile_summary"], health_full_time(s["reconcile_at"])))
    else:
        lines.append("还没跑过对账，点抽屉里「对账」看清单和日历差在哪")

    if not s["ntfy_ok"]:
        lines.append("补查：读取推送设置失败，暂时无法判定")
    elif not s["ntfy_enabled"]:
        lines.append("补查：ntfy 模式关着（打开后才会去服务器拉消息）")
    elif s["ntfy_topic"].strip() == "":
        lines.append("补查：没填主题（设置 → 输入渠道 → 其他入口 → 第三方通道里填）")
    elif s["catch_at"] <= 0:
        lines.append("补查：开了，还没跑过")
    elif s["catch_summary"].startswith("补查"):
        lines.append(s["catch_summary"])
    else:
        lines.append("补查：" + s["catch_summary"])

    if not s["harmony_ok"]:
        lines.append("写失败的推送：读取状态失败，暂时无法判定")
    elif s["ignored_count"] > 0:
        lines.append("有 %d 条推送没写进日历（进「第三方通道 → ntfy 模式」→ 消息记录里可看原因）"
                     % s["ignored_count"])
    else:
        lines.append("最近没有写失败的推送")
    return lines


# ---------------- CloudModels.inspect（Android 逐条） ----------------

def inspect_cloud_model(model_id):
    name = model_id.lower()
    vision_words = ["vl", "vision", "vlm", "-v-", "v-", "4o", "omni", "ocr", "llava", "pixtral",
                    "internvl", "minicpm-v", "glm-4v", "gpt-4.1", "gemini", "claude", "qvq"]
    text_words = ["embedding", "embed", "tts", "whisper", "rerank", "moderation",
                  "deepseek-chat", "deepseek-reasoner", "deepseek-coder",
                  "gpt-3.5", "text-", "davinci"]
    vision = next((w for w in vision_words if w in name), None)
    text_only = next((w for w in text_words if w in name), None)
    if vision is not None:
        return True, "看得到图（命中「%s」）" % vision
    if text_only is not None:
        return False, "像是纯文本模型，看不清截图"
    return True, "没在识别清单里，按「应该能看图」处理，报错时再换"


def build_cloud_item(cloud_on, has_key, model_id):
    if not cloud_on:
        return item("cloud_model", "云端模型", OK, "关着：识别只用本地规则或本地模型", ACTION_SETTINGS)
    if not has_key:
        return item("cloud_model", "云端模型", WARN, "开着但没填 API Key，现在不会调用云端", ACTION_SETTINGS)
    vision, _ = inspect_cloud_model(model_id)
    if not vision:
        return item("cloud_model", "云端模型", WARN,
                    "当前模型 %s 看着像纯文本模型，看不清截图" % model_id, ACTION_SETTINGS)
    return item("cloud_model", "云端模型", OK, "已开：%s" % model_id, ACTION_SETTINGS)


def build_local_item(local_on, model_name, size_mb, ready):
    if not local_on:
        return item("local_model", "本地模型", OK, "关着：不占空间；需要离线理解口语时再开", ACTION_SETTINGS)
    if not ready:
        return item("local_model", "本地模型", WARN,
                    "开着但 %s 没下载完，这一路会被跳过" % model_name, ACTION_SETTINGS)
    return item("local_model", "本地模型", OK,
                "已就绪：%s（%d MB）" % (model_name, size_mb), ACTION_SETTINGS)


def build_ntfy_poll_item(topic, last_at, now):
    if topic.strip() == "":
        return item("ntfy_poll", "自动补查", WARN,
                    "ntfy 模式开着但没填主题：进「第三方通道 → ntfy 模式」填一个主题才会开始拉取",
                    ACTION_SETTINGS)
    if last_at <= 0:
        return item("ntfy_poll", "自动补查", WARN,
                    "配了主题但还没成功拉过：检查网络，或在推送页点「立即补查」", ACTION_SETTINGS)
    hours = floor((now - last_at) / 3600000)
    if hours > 6:
        return item("ntfy_poll", "自动补查", WARN,
                    "上次补查是 %d 小时前：可能被系统限制了后台，把电池白名单打开" % hours,
                    ACTION_SETTINGS)
    return item("ntfy_poll", "自动补查", OK,
                "每 20 分钟主动拉一次，不依赖任何人的通知权限", ACTION_SETTINGS)


# ---------------- 鸿蒙检查项组装门槛（镜像 inspectHealth 的顺序/条件） ----------------

def compose_health_items(calendar_ok_item, target_item, notify_item, models, model_read_ok,
                         ntfy_mode_ok, ntfy_enabled, ntfy_topic, ntfy_last_at, now):
    """calendar_ok_item 传 None 表示无读写权限（不查目标日历）。"""
    items = [calendar_ok_item]
    if calendar_ok_item is not None and calendar_ok_item["status"] == OK and target_item is not None:
        items.append(target_item)
    items.append(notify_item)
    if model_read_ok:
        items.append(models[0])
        items.append(models[1])
    else:
        items.append(item("cloud_model", "云端模型", UNKNOWN, "读取模型设置失败，暂时无法判定", ACTION_NONE))
        items.append(item("local_model", "本地模型", UNKNOWN, "读取模型设置失败，暂时无法判定", ACTION_NONE))
    if not ntfy_mode_ok:
        items.append(item("ntfy_poll", "自动补查", UNKNOWN, "读取推送设置失败，暂时无法判定", ACTION_NONE))
    elif ntfy_enabled:
        items.append(build_ntfy_poll_item(ntfy_topic, ntfy_last_at, now))
    return items


# ---------------- 缓存解析（健康灯只读缓存） ----------------

def parse_health(raw):
    import json
    if raw is None or raw.strip() == "":
        return []
    try:
        arr = json.loads(raw)
    except Exception:
        return []
    if not isinstance(arr, list):
        return []
    out = []
    for it in arr:
        if not isinstance(it, dict):
            continue
        if not all(isinstance(it.get(k), str) for k in ("id", "label", "detail")):
            continue
        st = it.get("status")
        if not isinstance(st, int) or st not in (OK, UNKNOWN, WARN, BAD):
            st = UNKNOWN
        action = it.get("action") if isinstance(it.get("action"), str) else ACTION_NONE
        out.append(item(it["id"], it["label"], st, it["detail"], action))
    return out


# =============================== 用例 ===============================

NOW = 1767225600000  # 固定毫秒，避免真实时钟进入断言
ONE_HOUR = 3600000

# --- 健康灯：缓存 → 圆点/文案 ---
ok(health_chip_view([]) == ("检测中", "warn"), "无缓存 → 黄点 检测中")
ok(health_chip_view([item("a", "日历权限", OK, "")]) == ("状态正常", "ok"), "全部 OK → 绿点 状态正常")
ok(health_chip_view([item("a", "日历权限", WARN, ""), item("b", "通知权限", WARN, ""),
                     item("c", "云端模型", OK, "")]) == ("2 项可优化", "warn"), "WARN → 琥珀 N 项可优化")
ok(health_chip_view([item("a", "日历权限", BAD, ""), item("b", "通知权限", WARN, "")]) ==
   ("2 项可优化", "bad"), "BAD → 红点 N 项可优化(BAD+WARN 都算 pending)")
ok(health_chip_view([item("a", "日历权限", UNKNOWN, "")]) == ("0 项可优化", "warn"),
   "仅 UNKNOWN → 琥珀 0 项可优化（照 Android pending 只数 WARN 及以上）")
ok(health_chip_view([item("a", "日历权限", UNKNOWN, ""), item("b", "通知权限", WARN, "")]) ==
   ("1 项可优化", "warn"), "UNKNOWN+WARN → 1 项可优化")
ok(indicator([item("a", "x", OK, ""), item("b", "y", UNKNOWN, ""), item("c", "z", WARN, "")])["id"] == "c",
   "indicator 取最严重 WARN")
ok(indicator([item("a", "x", OK, ""), item("b", "y", BAD, "")])["id"] == "b", "indicator 取最严重 BAD")
ok(pending([item("a", "x", UNKNOWN, ""), item("b", "y", WARN, "")])[0]["id"] == "b",
   "pending 只数 WARN 及以上（不含 UNKNOWN）")
ok(indicator([]) is None, "空列表 indicator=None")

# --- 可见性过滤（ntfy 关隐藏补查；平台做不到永不显示） ---
all_items = [
    item("calendar_permission", "日历权限", OK, ""),
    item("ntfy_poll", "自动补查", WARN, ""),
    item("battery", "后台", OK, ""),
    item("autostart", "自启动", OK, ""),
    item("a11y", "截屏服务", OK, ""),
    item("cloud_model", "云端模型", OK, ""),
]
off_ids = [it["id"] for it in visible(all_items, False)]
on_ids = [it["id"] for it in visible(all_items, True)]
ok(off_ids == ["calendar_permission", "cloud_model"], "ntfy 关：旧缓存 ntfy_poll 被过滤")
ok(on_ids == ["calendar_permission", "ntfy_poll", "cloud_model"], "ntfy 开：保留补查")
ok("a11y" not in on_ids and "battery" not in on_ids and "autostart" not in on_ids,
   "a11y/battery/autostart 永远不显示（平台做不到，旧缓存也滤掉）")
ok(visible([], False) == [], "空缓存可见仍是空")

# --- 同步灯：level / chipLabel ---
base_ok = snapshot(reconcile_at=NOW, reconcile_summary="一致",
                   ntfy_enabled=True, ntfy_topic="bellnote-x")
ok(sync_level(base_ok) == LEVEL_OK, "全正常 → OK")
ok(sync_chip_label(base_ok) == "同步正常", "全正常 → 同步正常")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ignored_count=2,
             ntfy_enabled=True, ntfy_topic="bellnote-x")
ok(sync_level(s) == LEVEL_WARN and sync_chip_label(s) == "2 条未写入", "写失败 → WARN、N 条未写入")
s = snapshot(reconcile_at=NOW, reconcile_summary="缺 1 · 多 1 · 不一致 1",
             ntfy_enabled=True, ntfy_topic="bellnote-x")
ok(sync_level(s) == LEVEL_WARN and sync_chip_label(s) == "对账有差", "对账有差 → WARN 对账有差")
s = snapshot(reconcile_at=NOW, reconcile_summary="缺 1", ignored_count=1,
             ntfy_enabled=True, ntfy_topic="bellnote-x")
ok(sync_chip_label(s) == "1 条未写入", "写失败优先于对账有差（照 Android 顺序）")
s = snapshot(reconcile_at=0, reconcile_summary="")
ok(sync_level(s) == LEVEL_IDLE and sync_chip_label(s) == "推送未开", "从没对账且 ntfy 关 → IDLE 推送未开")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致")
ok(sync_level(s) == LEVEL_IDLE and sync_chip_label(s) == "推送未开", "对账一致但 ntfy 关 → 推送未开")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ntfy_enabled=True, ntfy_topic="")
ok(sync_level(s) == LEVEL_IDLE and sync_chip_label(s) == "补查未开", "ntfy 开主题空 → IDLE 补查未开")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ntfy_enabled=True, ntfy_topic="   ")
ok(sync_chip_label(s) == "补查未开", "主题只有空白也算空")
s = snapshot(reconcile_at=0, reconcile_summary="", ntfy_enabled=True, ntfy_topic="t")
ok(sync_level(s) == LEVEL_OK and sync_chip_label(s) == "同步正常", "从没对账但 ntfy 正常 → 同步正常（照 Android）")
# 跨文件读取失败保守
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ntfy_ok=False, ntfy_enabled=True, ntfy_topic="t")
ok(sync_level(s) == LEVEL_WARN, "ntfy 偏好读失败 → WARN（状态未知，不是 OK 也不是 IDLE）")
ok(sync_chip_label(s) == "推送状态未知", "ntfy 偏好读失败 → 保守显示推送状态未知（不再假称推送未开）")
s = snapshot(harmony_ok=False, reconcile_at=NOW, reconcile_summary="缺 1", ignored_count=3,
             ntfy_enabled=True, ntfy_topic="t")
ok(sync_level(s) == LEVEL_WARN and sync_chip_label(s) == "状态读取失败",
   "主偏好读失败 → WARN 状态读取失败（不伪造）")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ntfy_enabled=True, ntfy_topic="t", ignored_count=1)
ok(sync_level(s) == LEVEL_WARN, "ignored 非空即使 ntfy 正常也 WARN")

# --- 同步灯弹窗 recent 三行（文案照 Android，键用鸿蒙真实键） ---
lines = sync_recent_lines(base_ok)
ok(len(lines) == 3, "recent 恒为三行")
ok(lines[0] == "对账：一致（%s）" % health_full_time(NOW), "对账行：摘要（时间）")
ok(lines[1] == "补查：开了，还没跑过", "补查行：开了还没跑过")
ok(lines[2] == "最近没有写失败的推送", "写失败行：ignored 按空处理")
s = snapshot(reconcile_at=0)
lines = sync_recent_lines(s)
ok(lines[0] == "还没跑过对账，点抽屉里「对账」看清单和日历差在哪", "对账行：还没跑过")
ok(lines[1] == "补查：ntfy 模式关着（打开后才会去服务器拉消息）", "补查行：ntfy 关着")
s = snapshot(ntfy_enabled=True, ntfy_topic="")
ok(sync_recent_lines(s)[1] == "补查：没填主题（设置 → 输入渠道 → 其他入口 → 第三方通道里填）",
   "补查行：没填主题")
s = snapshot(ntfy_enabled=True, ntfy_topic="t", catch_at=NOW, catch_summary="补查：没有新消息")
ok(sync_recent_lines(s)[1] == "补查：没有新消息", "补查行：summary 已带「补查」前缀不重复叠")
s = snapshot(ntfy_enabled=True, ntfy_topic="t", catch_at=NOW, catch_summary="拉到 2 条")
ok(sync_recent_lines(s)[1] == "补查：拉到 2 条", "补查行：summary 不带前缀时补一层")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ignored_count=2)
lines = sync_recent_lines(s)
ok(lines[2] == "有 2 条推送没写进日历（进「第三方通道 → ntfy 模式」→ 消息记录里可看原因）",
   "写失败行：N 条")
s = snapshot(reconcile_at=NOW, reconcile_summary="一致", ntfy_ok=False, ntfy_enabled=True, ntfy_topic="t")
lines = sync_recent_lines(s)
ok(lines[1] == "补查：读取推送设置失败，暂时无法判定", "跨文件读失败：补查行如实说读不到")
ok(lines[0] == "对账：一致（%s）" % health_full_time(NOW) and lines[2] == "最近没有写失败的推送",
   "跨文件读失败不影响对账/写失败行")
s = snapshot(harmony_ok=False)
lines = sync_recent_lines(s)
ok(lines[0] == "对账：读取状态失败，暂时无法判定", "主偏好读失败：对账行如实")
ok(lines[2] == "写失败的推送：读取状态失败，暂时无法判定", "主偏好读失败：写失败行也如实（不再写最近没有写失败）")
ok(len(lines) == 3, "主偏好读失败仍三行")

# --- ignored_notices 解析（鸿蒙不写该键 → 0） ---
ok(parse_ignored_count("") == 0 and parse_ignored_count("   ") == 0, "空 ignored → 0")
ok(parse_ignored_count("1\u0002原因\u0002文本") == 1, "一条 ignored 记录 → 1")
ok(parse_ignored_count("1\u0002原因\u0002文本\u00012\u0002r\u0002t") == 2, "两条 ignored 记录 → 2")
ok(parse_ignored_count("坏记录\u0002只有两段") == 0, "字段不足的记录不计")

# --- 云端模型检查项 ---
it = build_cloud_item(False, False, "deepseek-flash")
ok(it["status"] == OK and it["detail"] == "关着：识别只用本地规则或本地模型", "云端关 → OK")
ok(it["action"] == ACTION_SETTINGS, "云端关动作=设置")
it = build_cloud_item(True, False, "deepseek-flash")
ok(it["status"] == WARN and it["detail"] == "开着但没填 API Key，现在不会调用云端", "云端开没 Key → WARN")
it = build_cloud_item(True, True, "deepseek-chat")
ok(it["status"] == WARN and it["detail"] == "当前模型 deepseek-chat 看着像纯文本模型，看不清截图",
   "纯文本模型 → WARN 同文案")
it = build_cloud_item(True, True, "deepseek-flash")
ok(it["status"] == OK and it["detail"] == "已开：deepseek-flash", "其它模型按能看图 → OK 已开：<model>")
it = build_cloud_item(True, True, "qwen-vl-plus")
ok(it["status"] == OK and it["detail"] == "已开：qwen-vl-plus", "视觉模型 → OK")
ok(inspect_cloud_model("qwen-vl-plus")[0] is True, "inspect：vl 视觉")
ok(inspect_cloud_model("glm-4v")[0] is True, "inspect：glm-4v 视觉")
ok(inspect_cloud_model("text-embedding-3")[0] is False, "inspect：text-embedding 纯文本")
ok(inspect_cloud_model("gpt-3.5-turbo")[0] is False, "inspect：gpt-3.5 纯文本")
ok(inspect_cloud_model("some-unknown-model")[0] is True, "inspect：不确定按能看图")
ok(inspect_cloud_model("gemini-embedding")[0] is True, "inspect：视觉词优先于纯文本词")
ok(inspect_cloud_model("deepseek-reasoner")[0] is False, "inspect：deepseek-reasoner 纯文本")
ok(inspect_cloud_model("DeepSeek-Chat")[0] is False, "inspect：大小写不敏感")

# --- 本地模型检查项 ---
it = build_local_item(False, "Gemma 3 1B · 标准", 657, False)
ok(it["status"] == OK and it["detail"] == "关着：不占空间；需要离线理解口语时再开", "本地关 → OK")
it = build_local_item(True, "Gemma 3 1B · 标准", 657, False)
ok(it["status"] == WARN and it["detail"] == "开着但 Gemma 3 1B · 标准 没下载完，这一路会被跳过",
   "本地开未就绪 → WARN")
it = build_local_item(True, "Gemma 3 1B · 标准", 657, True)
ok(it["status"] == OK and it["detail"] == "已就绪：Gemma 3 1B · 标准（657 MB）", "本地就绪 → OK 含名称/体积")
it = build_local_item(True, "Qwen2.5 0.5B · 中文", 521, True)
ok(it["detail"] == "已就绪：Qwen2.5 0.5B · 中文（521 MB）", "本地就绪 sizeMb 取整")
ok(build_local_item(True, "x", 1, False)["action"] == ACTION_SETTINGS, "本地动作=设置")

# --- 自动补查检查项 ---
it = build_ntfy_poll_item("", NOW, NOW)
ok(it["status"] == WARN and it["detail"] ==
   "ntfy 模式开着但没填主题：进「第三方通道 → ntfy 模式」填一个主题才会开始拉取", "补查：主题空 → WARN")
ok(it["action"] == ACTION_SETTINGS, "补查 主题空 动作=设置")
it = build_ntfy_poll_item("t", 0, NOW)
ok(it["status"] == WARN and it["detail"] ==
   "配了主题但还没成功拉过：检查网络，或在推送页点「立即补查」", "补查：没成功拉过 → WARN")
it = build_ntfy_poll_item("t", NOW - 7 * ONE_HOUR, NOW)
ok(it["status"] == WARN and it["detail"] ==
   "上次补查是 7 小时前：可能被系统限制了后台，把电池白名单打开", "补查：超过 6 小时 → WARN N 小时前")
ok(it["action"] == ACTION_SETTINGS, "补查 超 6 小时 动作=设置")
it = build_ntfy_poll_item("t", NOW - 6 * ONE_HOUR, NOW)
ok(it["status"] == OK, "补查：正好 6 小时 → OK（>6 才警告）")
it = build_ntfy_poll_item("t", NOW - 6 * ONE_HOUR - 59 * 60000, NOW)
ok(it["status"] == OK, "补查：6 小时 59 分仍按 6 小时 → OK")
it = build_ntfy_poll_item("t", NOW - 7 * ONE_HOUR - 5 * 60000, NOW)
ok(it["status"] == WARN and "7 小时前" in it["detail"], "补查：7 小时 5 分 → 7 小时前")
it = build_ntfy_poll_item("t", NOW - 3 * ONE_HOUR, NOW)
ok(it["status"] == OK and it["detail"] == "每 20 分钟主动拉一次，不依赖任何人的通知权限",
   "补查 OK 文案按鸿蒙 20 分钟")
ok("15 分钟" not in build_ntfy_poll_item("t", NOW - ONE_HOUR, NOW)["detail"],
   "补查 OK 文案不再写 Android 的 15 分钟")
it = build_ntfy_poll_item("t", NOW + 2 * ONE_HOUR, NOW)
ok(it["status"] == OK, "补查：上次时间在未来（时钟回拨）→ 不误报超时")
it = build_ntfy_poll_item("  ", NOW, NOW)
ok(it["status"] == WARN, "补查：空白主题按空处理")

# --- 检查项组装门槛：ntfy 关不出现；读失败 UNKNOWN；顺序照 Android ---
cal_ok = item("calendar_permission", "日历权限", OK, "已授权读写日历", ACTION_CALENDAR)
target = item("calendar_target", "目标日历", OK, "能写入日历（id=1）", ACTION_CALENDAR)
notify = item("notify", "通知权限", OK, "", ACTION_SETTINGS)
models_ok = (build_cloud_item(False, False, "deepseek-flash"), build_local_item(False, "Gemma 3 1B · 标准", 657, False))
items = compose_health_items(cal_ok, target, notify, models_ok, True, True, False, "", 0, NOW)
ids = [x["id"] for x in items]
ok(ids == ["calendar_permission", "calendar_target", "notify", "cloud_model", "local_model"],
   "顺序：日历权限→目标日历→通知→云端→本地；ntfy 关不出现补查")
items = compose_health_items(cal_ok, target, notify, models_ok, True, True, True, "", 0, NOW)
ids = [x["id"] for x in items]
ok(ids == ["calendar_permission", "calendar_target", "notify", "cloud_model", "local_model", "ntfy_poll"],
   "ntfy 开：补查排在最后")
ok(items[-1]["status"] == WARN, "ntfy 开但主题空 → 补查 WARN")
items = compose_health_items(cal_ok, target, notify, models_ok, True, True, True, "t", NOW - 60000, NOW)
ok(items[-1]["status"] == OK, "ntfy 开且有主题、刚补查过 → 补查 OK")
cal_warn = item("calendar_permission", "日历权限", WARN, "只有写入权限", ACTION_CALENDAR)
items = compose_health_items(cal_warn, target, notify, models_ok, True, False, True, "", 0, NOW)
ids = [x["id"] for x in items]
ok("calendar_target" not in ids, "无完整读写权限不查目标日历（照旧行为）")
ok(items[-1]["id"] == "ntfy_poll" and items[-1]["status"] == UNKNOWN,
   "bellnote_ntfy 读失败 → 补查 UNKNOWN 如实标无法判定，不隐藏成正常")
items = compose_health_items(cal_ok, target, notify, models_ok, False, True, False, "", 0, NOW)
m = [x for x in items if x["id"] in ("cloud_model", "local_model")]
ok(all(x["status"] == UNKNOWN and x["detail"] == "读取模型设置失败，暂时无法判定" for x in m),
   "模型偏好读失败 → 两项 UNKNOWN，不当成正常")

# --- 缓存解析（旧 JSON 数组格式兼容；坏数据不炸、不伪造正常） ---
parsed = parse_health('[{"id":"calendar_permission","label":"日历权限","status":0,"detail":"已授权读写日历",'
                      '"action":"CALENDAR"},{"id":"ntfy_poll","label":"自动补查","status":2,"detail":"x",'
                      '"action":"SETTINGS"}]')
ok(len(parsed) == 2 and parsed[0]["status"] == OK, "旧缓存 JSON 可解析")
ok(len(visible(parsed, False)) == 1 and visible(parsed, False)[0]["id"] == "calendar_permission",
   "旧缓存里 ntfy 项在 ntfy 关时被滤掉")
ok(parse_health("") == [] and parse_health("not-json") == [] and parse_health("{}") == [],
   "坏/空缓存 → 空列表（首页显示检测中）")
ok(parse_health('[{"id":"x","label":"x","status":99,"detail":"d","action":"zzz"}]')[0]["status"] == UNKNOWN,
   "未知状态值按 UNKNOWN")
ok(parse_health('[{"id":"x","label":"x","status":0,"detail":"d","action":"zzz"}]')[0]["action"] == "zzz",
   "动作字符串保留（未知动作不伪造）")

# --- 首页展示过滤：ntfy 读失败不假装关着，本轮重算与读缓存结论一致（审查非阻塞 4） ---
_cache_two = [
    item("calendar_permission", "日历权限", OK, "已授权读写日历", ACTION_CALENDAR),
    build_ntfy_poll_item("t", NOW - 60000, NOW),
]
_shown_fail = filter_for_display(_cache_two, False, True, True)
_shown_ntfy = [x for x in _shown_fail if x["id"] == "ntfy_poll"]
ok(len(_shown_ntfy) == 1 and _shown_ntfy[0]["status"] == UNKNOWN
   and _shown_ntfy[0]["detail"] == "读取推送设置失败，暂时无法判定"
   and _shown_ntfy[0]["action"] == ACTION_NONE,
   "ntfy 读失败：缓存里的 ntfy 补查项统一显示 UNKNOWN（不沿用旧 OK/WARN）")
ok(len(filter_for_display(_cache_two, True, False, True)) == 1,
   "ntfy 读得到且关着：补查项仍被过滤（旧缓存残留）")
ok(filter_for_display([], False, True, False) == [],
   "无健康缓存且 ntfy 读失败：仍为空 → 首页显示检测中")
import json as _json
_fresh_items = compose_health_items(cal_ok, target, notify, models_ok, True, False, True, "t", NOW - 60000, NOW)
_fresh_shown = filter_for_display(_fresh_items, False, True, True)
_cached_same = parse_health(_json.dumps(_fresh_items, ensure_ascii=False))
_cached_shown = filter_for_display(_cached_same, False, True, True)
ok([(x["id"], x["status"], x["detail"]) for x in _fresh_shown]
   == [(x["id"], x["status"], x["detail"]) for x in _cached_shown],
   "ntfy 读失败：首页本轮重算与读缓存同一结论（不会一琥珀一正常）")
ok(sum(1 for x in _fresh_shown if x["id"] == "ntfy_poll") == 1,
   "ntfy 读失败：本轮结果里补查 UNKNOWN 不重复")

# --- B1 回归：WorkScheduler 独立进程写盘后，不清进程缓存会读旧值；读前清缓存立即读到新值 ---
class _PrefsModel:
    """模拟 UI 进程 preferences 内存缓存 + WorkScheduler 独立进程直接写盘（不是 ArkTS 运行）。"""

    def __init__(self, disk):
        self.disk = dict(disk)
        self.cache = None

    def load_ui_cache(self):
        self.cache = dict(self.disk)

    def clear_ui_cache(self):
        self.cache = None

    def background_put(self, key, value):
        self.disk[key] = value

    def get(self, key, default=None):
        if self.cache is None:
            self.cache = dict(self.disk)
        return self.cache.get(key, default)


def _snap_from(store):
    return snapshot(
        reconcile_at=store.get("reconcile_last_at", 0),
        reconcile_summary=store.get("reconcile_last_summary", ""),
        ignored_count=parse_ignored_count(store.get("ignored_notices", "")),
        ntfy_ok=True,
        ntfy_enabled=store.get("ntfy_enabled", False) is True,
        ntfy_topic=store.get("ntfy_topic", ""),
        catch_at=store.get("ntfy_last_at", 0),
        catch_summary=store.get("ntfy_last_summary", ""),
    )


_disk0 = {
    "reconcile_last_at": NOW - ONE_HOUR, "reconcile_last_summary": "一致", "ignored_notices": "",
    "ntfy_enabled": True, "ntfy_topic": "t", "ntfy_last_at": 0, "ntfy_last_summary": "",
}
_store = _PrefsModel(_disk0)
_store.load_ui_cache()  # UI 进程启动/回首页时已读过，缓存里是对账一致 + 还没补查过
# 后台独立进程：对账发现差异 + ntfy 补查成功（都不经过 UI 的 onPageShow）
_store.background_put("reconcile_last_at", NOW)
_store.background_put("reconcile_last_summary", "缺 2 · 不一致 1")
_store.background_put("ntfy_last_at", NOW)
_store.background_put("ntfy_last_summary", "补查：拉到 3 条，写进日历 3 条，没写 0 条")

_stale = _snap_from(_store)
ok(sync_level(_stale) == LEVEL_OK and sync_chip_label(_stale) == "同步正常",
   "B1 复现（旧路径）：后台已写对账差异，不清缓存仍显示 OK「同步正常」")
ok(sync_recent_lines(_stale)[1] == "补查：开了，还没跑过",
   "B1 复现（旧路径）：后台已补查成功，弹窗仍写「还没跑过」")
ok(build_ntfy_poll_item(_stale["ntfy_topic"], _stale["catch_at"], NOW)["status"] == WARN,
   "B1 复现（旧路径）：旧 ntfy 时间会让体检/重算写出错误 WARN 补查项")

# 修法：读灯/重算/开体检页在 getPreferences 前 clearStatusPrefsCache（镜像 = clear_ui_cache）
_store.clear_ui_cache()
_fresh = _snap_from(_store)
ok(sync_level(_fresh) == LEVEL_WARN and sync_chip_label(_fresh) == "对账有差",
   "B1 回归：清缓存后不经回前台直接触发刷新 → 立即读到后台新对账「对账有差」")
ok(sync_recent_lines(_fresh)[0] == "对账：缺 2 · 不一致 1（%s）" % health_full_time(NOW),
   "B1 回归：点灯弹窗对账行是后台新值")
ok(sync_recent_lines(_fresh)[1] == "补查：拉到 3 条，写进日历 3 条，没写 0 条",
   "B1 回归：点灯弹窗补查行是后台新值")
ok(build_ntfy_poll_item(_fresh["ntfy_topic"], _fresh["catch_at"], NOW)["status"] == OK,
   "B1 回归：后台刚补查完不经回前台 → 自动补查项 OK（不再把旧 WARN 写进 health_cache）")

# 反向：后台把差异改成一致，旧缓存不能继续误报「对账有差」
_store2 = _PrefsModel({
    "reconcile_last_at": NOW - ONE_HOUR, "reconcile_last_summary": "缺 1",
    "ntfy_enabled": True, "ntfy_topic": "t", "ntfy_last_at": NOW, "ntfy_last_summary": "补查：没有新消息",
})
_store2.load_ui_cache()
_store2.background_put("reconcile_last_at", NOW)
_store2.background_put("reconcile_last_summary", "一致")
ok(sync_chip_label(_snap_from(_store2)) == "对账有差",
   "B1 复现（旧路径）：后台已改回一致，旧缓存仍误报「对账有差」")
_store2.clear_ui_cache()
ok(sync_chip_label(_snap_from(_store2)) == "同步正常",
   "B1 回归：清缓存后立即回到「同步正常」")

# --- 用户可见文案不出现平台名 ---
texts = []
texts += [sync_chip_label(snapshot(reconcile_at=NOW, reconcile_summary="一致",
                                    ntfy_enabled=True, ntfy_topic="t"))]
texts += sync_recent_lines(base_ok)
texts += [build_cloud_item(True, True, "deepseek-chat")["detail"], build_local_item(True, "n", 1, True)["detail"],
          build_local_item(True, "n", 1, False)["detail"], build_ntfy_poll_item("", 0, NOW)["detail"],
          build_ntfy_poll_item("t", NOW - ONE_HOUR, NOW)["detail"]]
bad = [t for t in texts if ("鸿蒙" in t or "Android" in t or "安卓" in t or "Harmony" in t)]
ok(len(bad) == 0, "用户可见文案不出现平台名")

# =============================== 源码接线只读核对（静态文本，不执行 ArkTS） ===============================
import os

_ETS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    "entry", "src", "main", "ets")
_index = open(os.path.join(_ETS, "pages", "Index.ets"), encoding="utf-8").read()
_health = open(os.path.join(_ETS, "pages", "HealthPage.ets"), encoding="utf-8").read()
_inspector = open(os.path.join(_ETS, "data", "HealthInspector.ets"), encoding="utf-8").read()
_ntfy = open(os.path.join(_ETS, "ntfy", "NtfyReceive.ets"), encoding="utf-8").read()

ok("@State @Watch('onScreenChange') screen" in _index, "接线：Index screen 变更监听")
ok("healthChipView" in _index and "readCachedHealth" in _index and "refreshHealthCache" in _index,
   "接线：Index 读缓存 + 过期重算")
ok("5 * 60 * 1000" in _index, "接线：Index 5 分钟阈值")
ok("Text('1 项可优化')" not in _index and "Text('推送未开')" not in _index,
   "接线：首页两颗灯不再写死静态文案")
ok("unimplemented('同步状态')" not in _index and "this.showSyncStatus()" in _index,
   "接线：同步灯点击走真实弹窗")
ok("title: '同步状态'" in _index and "value: '去对账'" in _index and "value: '知道了'" in _index,
   "接线：同步状态弹窗标题/按钮")
ok("syncChipLabelOf" in _index and "syncLevelOf" in _index and "syncRecentLines" in _index,
   "接线：Index 用 StatusLines 等价规则")
ok("inspectHealth" in _health and "readCachedHealth" in _health and "saveHealthCache" in _health,
   "接线：HealthPage 复用共享检查与缓存")
ok("syncRecentLines" in _health and "readStatusSnapshot" in _health, "接线：HealthPage 最近状态走共享规则")
ok("catchup_last_at" not in _health and "catchup_last_summary" not in _health,
   "接线：HealthPage 不再读鸿蒙不存在的 catchup_last_* 键")
ok("'ntfy_last_at'" in _ntfy and "'ntfy_last_summary'" in _ntfy and "'ntfy_enabled'" in _ntfy
   and "'ntfy_topic'" in _ntfy and "PREFS = 'bellnote_ntfy'" in _ntfy,
   "键名：NtfyReceive 真实键（ntfy_last_at/ntfy_last_summary/ntfy_enabled/ntfy_topic @ bellnote_ntfy）")
ok("'ntfy_last_at'" in _inspector and "'ntfy_last_summary'" in _inspector
   and "NTFY_PREFS_NAME = 'bellnote_ntfy'" in _inspector,
   "键名：HealthInspector 读的 ntfy 键与 NtfyReceive 一致")
ok(_inspector.count("p.put(") == 2 and "p.put(KEY_HEALTH_CACHE" in _inspector
   and "p.put(KEY_HEALTH_AT" in _inspector and "q.put(" not in _inspector,
   "只读边界：HealthInspector 仅写 health_cache/health_cached_at，不写 ntfy 数据")
ok("每 20 分钟主动拉一次" in _inspector and "每 15 分钟主动拉一次" not in _inspector,
   "接线：补查 OK 文案按 20 分钟（非 Android 15）")
ok("new HealthItem('a11y'" not in _inspector and "new HealthItem('battery'" not in _inspector
   and "new HealthItem('autostart'" not in _inspector,
   "平台限制：不产生 a11y/battery/autostart 检查项（不伪造正常）")
ok("UNSUPPORTED_IDS: string[] = ['a11y', 'battery', 'autostart']" in _inspector,
   "平台限制：旧缓存里的 a11y/battery/autostart 也被过滤")
ok("'cloud_model', '云端模型', STATUS_UNKNOWN" in _inspector
   and "'local_model', '本地模型', STATUS_UNKNOWN" in _inspector
   and "'ntfy_poll', '自动补查', STATUS_UNKNOWN" in _inspector,
   "读失败保守：云端/本地/补查读不到时 UNKNOWN 而非正常")


def _slice(src, marker, length=1800):
    i = src.find(marker)
    return src[i:i + length] if i >= 0 else ""


# --- B1 修复静态接线（跨进程 preferences 旧缓存） ---
ok("removePreferencesFromCache" in _inspector and "name: NTFY_PREFS_NAME" in _inspector
   and "name: HEALTH_PREFS_NAME" in _inspector,
   "B1 接线：HealthInspector 清 bellnote_ntfy + bellnote_harmony 两份进程缓存")
ok("await clearStatusPrefsCache(ctx);\n  return await readNtfyStateNow(ctx);" in _inspector,
   "B1 接线：readNtfyState 公开入口先清缓存；内部 readNtfyStateNow 不清（避免清掉同轮先读的值）")
_rs = _slice(_inspector, "export async function readStatusSnapshot")
ok("await clearStatusPrefsCache(ctx);" in _rs
   and _rs.find("await clearStatusPrefsCache(ctx);") < _rs.find("preferences.getPreferences")
   and "readNtfyStateNow(ctx)" in _rs and "await readNtfyState(ctx)" not in _rs,
   "B1 接线：readStatusSnapshot 先清缓存再读主偏好与 ntfy（不会先读后清）")
_rc = _slice(_inspector, "export async function readCachedHealth")
ok("await clearStatusPrefsCache(ctx);" in _rc
   and _rc.find("await clearStatusPrefsCache(ctx);") < _rc.find("preferences.getPreferences")
   and "readNtfyStateNow(ctx)" in _rc and "filterForDisplay(" in _rc,
   "B1 接线：readCachedHealth 先清缓存再读，ntfy 读失败走 filterForDisplay")
_ih = _slice(_inspector, "export async function inspectHealth")
ok("await clearStatusPrefsCache(ctx);" in _ih and "readNtfyStateNow(ctx)" in _ih,
   "B1 接线：inspectHealth 读模型/ntfy 前清缓存")
_rh = _slice(_inspector, "export async function refreshHealthCache")
ok("filterForDisplay(items, mode.ok, mode.enabled, !mode.ok)" in _rh,
   "非阻塞4：重算结果按同一 ntfy 过滤后再给首页（与读缓存同结论）")
ok("export function filterForDisplay(items: HealthItem[], ntfyOk: boolean, ntfyOn: boolean" in _inspector
   and "读取推送设置失败，暂时无法判定" in _inspector,
   "接线：filterForDisplay 读失败时给 UNKNOWN 补查项")

_only = _slice(_index, "private async refreshStatusOnly")
ok("await refreshNtfyPrefs(ctx);" in _only
   and _only.find("await refreshNtfyPrefs(ctx);") < _only.find("readStatusSnapshot(ctx)")
   and "await this.freshHarmonyPrefs();" in _only,
   "B1 接线：Index.refreshStatusOnly 读前清两文件缓存、读后重取 this.prefs")
_hif = _slice(_index, "private async refreshHealthIfStale")
ok("await refreshNtfyPrefs(ctx);" in _hif
   and _hif.find("await refreshNtfyPrefs(ctx);") < _hif.find("readCachedHealth(ctx)")
   and _hif.find("await refreshNtfyPrefs(ctx);") < _hif.find("refreshHealthCache(ctx)")
   and "await this.freshHarmonyPrefs();" in _hif,
   "B1 接线：Index.refreshHealthIfStale 读缓存/重算前清缓存、之后重取 this.prefs")
_shs = _slice(_index, "private async showSyncStatus")
ok("await this.refreshStatusOnly();" in _shs
   and _shs.find("await this.refreshStatusOnly();") < _shs.find("this.statusLines.length"),
   "B1 接线：点同步灯先 refreshStatusOnly（读前清缓存）再拼弹窗")
ok("refreshStatusArea();" in _slice(_index, "private onScreenChange"),
   "B1 接线：回首页（@Watch screen）走 refreshStatusArea（含清缓存）")
_hp_load = _slice(_health, "private async loadCacheAndRecent")
ok("await refreshNtfyPrefs(ctx);" in _hp_load
   and _hp_load.find("await refreshNtfyPrefs(ctx);") < _hp_load.find("await readCachedHealth(ctx)"),
   "B1 接线：HealthPage.loadCacheAndRecent 读缓存/最近状态前清缓存")

# --- 审查非阻塞项的顺带修正（静态接线） ---
ok(_shs.find("value: '去对账'") >= 0 and _shs.find("value: '知道了'") >= 0
   and _shs.find("value: '去对账'") < _shs.find("value: '知道了'"),
   "弹窗按钮顺序：primaryButton（左）去对账 在 知道了（右）之前（对齐 Android neutral 左 / positive 右）")
ok("return '推送状态未知';" in _inspector and "this.statusLabel = '推送未开'" not in _only,
   "非阻塞2：ntfy 读失败 chip 改「推送状态未知」，不再假称「推送未开」")
ok("写失败的推送：读取状态失败，暂时无法判定" in _inspector,
   "非阻塞3：主偏好读失败时写失败行也如实标无法判定")

print("PASS %d/%d" % (_passed, _passed + _failed))
raise SystemExit(0 if _failed == 0 else 1)
