"""镜像校验：harmony 的 AiSettings.ets 规则（地址校验 / 模型看图判断 / parseIds / 旧键推断）。
这是 Python 镜像清单，不是编译后的 ArkTS 单测；用例来自 Android CloudEndpointTest.kt 与 CloudModels.inspect。
"""
import json
import re

DEFAULT_BASE_URL = "https://api.deepseek.com"
SCHEME_PREFIX = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.\-]*://")


def is_private_host(host):
    h = host.strip().lower()
    if h.startswith("["):
        h = h[1:]
    if h.endswith("]"):
        h = h[:-1]
    if not h:
        return False
    if h == "localhost" or h.endswith(".local"):
        return True
    parts = h.split(".")
    if len(parts) == 4:
        if not all(p.isdigit() for p in parts):
            return False
        nums = [int(p) for p in parts]
        if any(n < 0 or n > 255 for n in nums):
            return False
        a, b = nums[0], nums[1]
        return (a == 10 or a == 127 or (a == 172 and 16 <= b <= 31)
                or (a == 192 and b == 168) or (a == 169 and b == 254))
    if h == "::1":
        return True
    return h.startswith("fe80:") or h.startswith("fc") or h.startswith("fd")


def host_of(url):
    without_scheme = url.split("://", 1)[1] if "://" in url else url
    authority = without_scheme.split("/", 1)[0]
    authority = authority.split("?", 1)[0].split("#", 1)[0]
    if "@" in authority:
        authority = authority.rsplit("@", 1)[1]
    if authority.startswith("["):
        end = authority.find("]")
        return authority[1:end] if end > 0 else authority[1:]
    return authority.split(":", 1)[0]


def normalize(raw):
    text = raw.strip().rstrip("/")
    if not text:
        return DEFAULT_BASE_URL
    if text in ("http:", "https:"):
        return raw.strip()
    if SCHEME_PREFIX.match(text):
        return text
    host = host_of(text)
    return ("http://" if is_private_host(host) else "https://") + text


def check(raw):
    normalized = normalize(raw)
    if re.search(r"\s", normalized):
        return False, normalized, "地址写得不像一个网址", False
    m = re.match(r"^([a-zA-Z][a-zA-Z0-9+.\-]*):\/\/", normalized)
    scheme = m.group(1).lower() if m else ""
    if scheme not in ("http", "https"):
        return False, normalized, "只支持 http:// 或 https://", False
    rest = normalized[len(scheme) + 3:]
    host = host_of(normalized)
    if not rest or not host:
        return False, normalized, "没认出服务器地址", False
    if not re.match(r"^[A-Za-z0-9._~%!$&'()*+,;=:\-\[\]]+$", host):
        return False, normalized, "地址写得不像一个网址", False
    if scheme == "http":
        if not is_private_host(host):
            return (False, normalized,
                    "公网地址必须用 https://；http:// 只允许本机或家里的局域网（127.0.0.1 / 192.168 / 10 / 172.16）",
                    False)
        return True, normalized, "", True
    return True, normalized, "", False


def inspect(model_id):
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


def parse_ids(body):
    raw = []
    try:
        node = json.loads(body)
        if isinstance(node, list):
            items = node
        else:
            items = node.get("data") if isinstance(node, dict) else []
        if isinstance(items, list):
            for item in items:
                if isinstance(item, dict) and isinstance(item.get("id"), str):
                    raw.append(item["id"])
    except Exception:
        pass
    ids = []
    for i in raw:
        if i.strip() and len(i) < 80 and i not in ids:
            ids.append(i)
    if ids:
        return ids
    for i in re.findall(r'"id"\s*:\s*"([^"]+)"', body):
        if i not in ids:
            ids.append(i)
    return ids


def cloud_enabled(store):
    if "cloud_model_enabled" in store:
        return store["cloud_model_enabled"]
    return store.get("ocr_engine", "") not in ("local", "llm")


def local_enabled(store):
    if "local_model_enabled" in store:
        return store["local_model_enabled"]
    return store.get("ocr_engine", "") == "llm"


def ai_image(store):
    if "ai_image" in store:
        return store["ai_image"]
    return cloud_enabled(store) or local_enabled(store)


passed = 0
failed = 0


def ok(cond, name):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL:", name)


# CloudEndpointTest.kt
ok(normalize("") == DEFAULT_BASE_URL, "空地址回默认")
c = check("")
ok(c[0] and c[1] == DEFAULT_BASE_URL and not c[3], "默认地址校验通过")
c = check("https://api.openai.com/v1/")
ok(c[0] and c[1] == "https://api.openai.com/v1" and not c[3], "合法 https 不改写")
for raw in ("http://api.example.com/v1", "http://8.8.8.8/v1", "http://172.32.0.1/v1"):
    c = check(raw)
    ok((not c[0]) and "https" in c[2], "公网 http 拒绝: " + raw)
for raw in ("http://127.0.0.1:8000/v1", "http://localhost:1234", "http://192.168.1.9:8080/v1",
            "http://10.0.0.5/v1", "http://172.20.3.4/v1"):
    c = check(raw)
    ok(c[0] and c[3], "局域网 http 明文放行: " + raw)
for raw in ("http://", "ftp://example.com", "://nohost", "https://"):
    c = check(raw)
    ok((not c[0]) and bool(c[2]), "畸形/不支持协议拒绝: " + raw)
ok(normalize("api.deepseek.com") == "https://api.deepseek.com", "主机名补 https")
ok(normalize("192.168.1.10:8080") == "http://192.168.1.10:8080", "私网 IP 补 http")
ok(normalize("localhost:8000/v1") == "http://localhost:8000/v1", "localhost 补 http")
reason = check("http://api.example.com/v1")[2]
ok("sk-" not in reason and "Bearer" not in reason, "报错不含 Key/Bearer")
ok(check("https://api.example.com/v1")[0], "https 通过")

# CloudModels.inspect
v, r = inspect("qwen-vl-plus")
ok(v and "vl" in r, "inspect 视觉词")
v, r = inspect("deepseek-chat")
ok((not v) and r == "像是纯文本模型，看不清截图", "inspect 纯文本")
v, r = inspect("some-unknown-model")
ok(v and r.startswith("没在识别清单里"), "inspect 未知按可看图")
v, r = inspect("text-embedding-3")
ok(not v, "inspect text-embedding 纯文本")
v, r = inspect("glm-4v")
ok(v and "glm-4v" in r, "inspect glm-4v 视觉")

# parseIds
ok(parse_ids('{"data":[{"id":"qwen-vl-plus"},{"id":"deepseek-chat"},{"id":"qwen-vl-plus"}]}') ==
   ["qwen-vl-plus", "deepseek-chat"], "parseIds data 去重保序")
ok(parse_ids('{"data":[{"id":"a"},{"id":""},{"id":"' + "x" * 80 + '"}]}') == ["a"], "parseIds 过滤空/超长")
ok(parse_ids('{data:[{"id":"fallback-vl"}]}') == ["fallback-vl"], "parseIds 正则兜底")
ok(parse_ids('[{"id":"root-a"}]') == ["root-a"], "parseIds 根数组")

# Prefs 旧键推断
ok(cloud_enabled({}) is True, "cloud 默认开")
ok(cloud_enabled({"ocr_engine": "local"}) is False, "cloud 老引擎 local 关")
ok(cloud_enabled({"ocr_engine": "llm"}) is False, "cloud 老引擎 llm 关")
ok(cloud_enabled({"cloud_model_enabled": False, "ocr_engine": "auto"}) is False, "cloud 显式键优先")
ok(local_enabled({}) is False, "local 默认关")
ok(local_enabled({"ocr_engine": "llm"}) is True, "local 老引擎 llm 开")
ok(local_enabled({"local_model_enabled": False, "ocr_engine": "llm"}) is False, "local 显式键优先")
ok(ai_image({}) is True, "ai_image 默认跟卡: cloud true")
ok(ai_image({"cloud_model_enabled": False}) is False, "ai_image 默认跟卡: both false")
ok(ai_image({"cloud_model_enabled": False, "local_model_enabled": True}) is True, "ai_image 默认跟卡: local true")
ok(ai_image({"ai_image": False}) is False, "ai_image 显式键优先")

print("PASS %d/%d" % (passed, passed + failed))
raise SystemExit(0 if failed == 0 else 1)
