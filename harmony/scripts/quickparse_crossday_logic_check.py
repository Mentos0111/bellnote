# -*- coding: utf-8 -*-
"""
鸿蒙「一句话记一条」本地解析 · 跨天时间段规则 —— Python 镜像校验，**不是编译后的 ArkTS，也不是 ArkTS 单测**。

为什么存在：仓库没有 Harmony 单元测试目录。这里把
- harmony/entry/src/main/ets/parser/QuickParse.ets 的 quickParse 改动
  （RANGE_LINK、日期词按最先出现者取、结束日期判断、标题清理、5..1440 时长限制）
- harmony/entry/src/main/ets/ai/TodoAiExtractor.ets 的 textSystemPrompt 新增跨天规则
用 Python 抄一遍，逐条对照安卓蓝本 5fa8194 的 QuickParseTest（本次新增 4 条 + 原有 25 条回归）
与 TextExtractorTest（本次新增 1 条提示词断言）。

注意：
- 这是逻辑镜像，不是 ArkTS 编译/运行结果；真机与 ArkTS 单测均未做。
- 鸿蒙没有移植 LocalLlm（TodoAiExtractor.ets 明确写「不含本地模型」），所以安卓
  LocalLlm 本次新增的离线提示词在鸿蒙没有对应函数，本脚本不做镜像。
- 安卓 QuickParseTest 的「多行文本取第一行能解析的」走的是 QuickParse.parseFirstLine；
  鸿蒙没有同名函数，这里按安卓实现（逐行 trim、长度 < 2 跳过、parse 第一行成功的）调用镜像的 quick_parse。

基准时间固定 2026-11-11 23:00（周三），与安卓 QuickParseTest 一致。

运行：`python harmony/scripts/quickparse_crossday_logic_check.py`（或 `tools\\py.cmd harmony/scripts/quickparse_crossday_logic_check.py`）。
"""
import math
import os
import re
from datetime import datetime, timedelta

PARSED_DEFAULT_DURATION_MINUTES = 15

DAY_WORDS = ['大后天', '后天', '明天', '明日', '明早', '明晚', '今天', '今日', '今晚', '今早']


def day_word_of(word):
    table = {
        '大后天': (3, ''), '后天': (2, ''),
        '明天': (1, ''), '明日': (1, ''),
        '明早': (1, '早上'), '明晚': (1, '晚上'),
        '今天': (0, ''), '今日': (0, ''),
        '今晚': (0, '晚上'), '今早': (0, '早上'),
    }
    return table.get(word, (0, ''))


WEEKDAY = re.compile(r'(这|本|下)?(?:周|星期|礼拜)([一二三四五六日天])')
MONTH_DAY = re.compile(r'(?:(\d{1,2})\s*月\s*)?(\d{1,2})\s*[日号]')
DURATION = re.compile(r'(\d+(?:\.\d+)?)\s*(?:个)?\s*(小时|钟头)|(\d{1,3})\s*分钟')
RELATIVE = re.compile(r'(\d{1,2}|半)\s*(?:个)?\s*(小时|钟头|分钟)\s*(?:之?后|以后)')
TIME_TOKEN = re.compile(
    r'(上午|早上|早晨|凌晨|中午|下午|傍晚|晚上|夜里|晚)?\s*(\d{1,2})\s*[:：点时]\s*(半|\d{1,2})?\s*分?')
# 与 QuickParse.ets 的 RANGE_LINK 逐字同形
RANGE_LINK = re.compile(
    r'(?:(?:一直|持续|再)?(?:待到|呆到|待至|呆至|等到|直到|到|至)|[~～\-—－–])\s*'
    r'(?:(?:(下|这|本)?(?:周|星期|礼拜)([一二三四五六日天])'
    r'|(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?'
    r'|(大后天|后天|明天|明日|今天|今日|次日|翌日|第二天)))?\s*(?:的)?\s*$')
DEADLINE_BEFORE = re.compile(r'(?:截止|截至|最晚|限)\s*(?:到|至)?\s*$')
DEADLINE_AFTER = re.compile(r'^[\s，,、]*(?:之前|以前|之内|以内|之后|以后|为止|前|后)')
TITLE_NOISE = ['提醒我', '记得', '帮我', '给我', '我要', '需要', '安排']
LEADING_BULLET = re.compile(r'^[\s·•‧∙\-—*]+')
LEADING_LABEL = re.compile(r'^(?:群|系统|重要)?(?:通知|公告|提醒)\s*[：:]\s*')


def cn_digit(c):
    return {'零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4,
            '五': 5, '六': 6, '七': 7, '八': 8, '九': 9}.get(c, -1)


def cn_to_int(raw):
    """中文读数 → 数字：五、十、十五、二十五、五十、五十九；认不出返回 -1。"""
    text = raw.strip()
    if len(text) == 0:
        return -1
    if len(text) == 1:
        return 10 if text == '十' else cn_digit(text[0])
    ten = text.find('十')
    if ten < 0:
        value = 0
        for ch in text:
            d = cn_digit(ch)
            if d < 0:
                return -1
            value = value * 10 + d
        return value
    tens = 1 if ten == 0 else cn_digit(text[0])
    if tens < 0:
        return -1
    ones = 0
    if ten != len(text) - 1:
        if len(text[ten + 1:]) != 1:
            ones = 0
        else:
            ones = cn_digit(text[-1])
            if ones < 0:
                return -1
    return tens * 10 + ones


def normalize_numbers(text):
    def hour_sub(m):
        v = cn_to_int(m.group(0))
        return m.group(0) if v < 0 else str(v)

    out = re.sub(r'[零〇一二两三四五六七八九十]{1,3}(?=\s*[点时])', hour_sub, text)

    def minute_sub(m):
        v = cn_to_int(m.group(3))
        return m.group(1) + m.group(2) + (m.group(3) if v < 0 else str(v))

    out = re.sub(
        r'([点时])(\s*)([零〇一二两三四五六七八九十]{1,3})'
        r'(?=\s*(?:分|到|至|~|～|-|—|－|–|$|[，,。；;、]))',
        minute_sub, out)
    return out


def minute_of(raw):
    if raw == '半':
        return 30
    if len(raw) > 0:
        try:
            return int(raw)
        except ValueError:
            return 0
    return 0


def to24(prefix, hour):
    if len(prefix) == 0:
        return hour
    if prefix == '中午':
        return hour + 12 if 1 <= hour <= 5 else 12
    if prefix in ('下午', '傍晚', '晚上', '夜里', '晚'):
        return hour + 12 if 0 <= hour <= 11 else hour
    if prefix == '凌晨':
        return 0 if hour == 12 else hour
    return hour


def is_cjk(code):
    return 0x4e00 <= code <= 0x9fff


def trim_chars(s, chars):
    a = 0
    b = len(s)
    while a < b and chars.find(s[a]) >= 0:
        a += 1
    while b > a and chars.find(s[b - 1]) >= 0:
        b -= 1
    return s[a:b]


def clean_title(rest, raw):
    text = LEADING_BULLET.sub('', rest)
    text = LEADING_LABEL.sub('', text)
    for noise in TITLE_NOISE:
        text = ' '.join(text.split(noise))
    text = re.sub(r'\s+', ' ', text)
    out = ''
    for i, ch in enumerate(text):
        if ch == ' ':
            prev = ord(text[i - 1]) if i > 0 else 0
            nxt = ord(text[i + 1]) if i + 1 < len(text) else 0
            next_ch = text[i + 1] if i + 1 < len(text) else ''
            if is_cjk(prev) and is_cjk(nxt):
                continue
            if '，。、；：！？,.;:'.find(next_ch) >= 0:
                continue
            if len(out) == 0:
                continue
        out += ch
    out = trim_chars(out.strip(), '，,。.、；;：: 的')
    if len(out) == 0:
        return None
    return out[:40] if len(out) > 40 else out


def add_days(d, days):
    return d + timedelta(days=days)


def make_date(year, month, day):
    """年月日都合法才返回该日，否则 None（对齐 LocalDate.of 的校验）。"""
    if month < 1 or month > 12 or day < 1 or day > 31:
        return None
    try:
        return datetime(year, month, day)
    except ValueError:
        return None


def add_years_clamped(d, years):
    """加年：2 月 29 日遇非闰年落到 2 月 28 日（对齐 LocalDate.plusYears）。"""
    y = d.year + years
    try:
        return d.replace(year=y)
    except ValueError:
        return d.replace(year=y, day=28)


def add_years_js(d, years):
    """JS `new Date(y + 1, m, d)` 的溢出行为：2 月 29 日遇非闰年落到 3 月 1 日。"""
    y = d.year + years
    try:
        return d.replace(year=y)
    except ValueError:
        return d.replace(year=y, day=28) + timedelta(days=1)


def remove_time_with_deadline(text, range_start, range_end):
    """把时间点连同前后紧贴的期限词一起剪掉。"""
    frm = range_start
    to = range_end
    before = DEADLINE_BEFORE.search(text[:frm])
    if before is not None:
        frm = before.start()
    after = DEADLINE_AFTER.search(text[to:])
    if after is not None:
        to = to + (after.end() - after.start())
    return text[:frm] + text[to:]


def quick_parse(inp, now):
    """镜像 QuickParse.ets 的 quickParse(now)（now 为本地时间 datetime）。"""
    raw = inp.strip()
    if len(raw) == 0:
        return None
    rest = normalize_numbers(raw)

    # 「2 小时后」这种相对说法，必须先于时长判断
    rel = RELATIVE.search(rest)
    if rel is not None:
        value = 0.5 if rel.group(1) == '半' else float(rel.group(1))
        unit = rel.group(2)
        minutes = int(value * 60) if (unit.startswith('小时') or unit == '钟头') else int(value)
        title = clean_title(rest[:rel.start()] + rest[rel.end():], raw)
        if title is None:
            return None
        return {'title': title, 'start': now + timedelta(minutes=minutes),
                'durationMinutes': PARSED_DEFAULT_DURATION_MINUTES}

    duration = PARSED_DEFAULT_DURATION_MINUTES
    dur = DURATION.search(rest)
    if dur is not None:
        hours = float(dur.group(1)) if dur.group(1) is not None else float('nan')
        minutes = int(dur.group(3)) if dur.group(3) is not None else None
        if not math.isnan(hours):
            duration = int(hours * 60)
        elif minutes is not None:
            duration = minutes
        duration = max(5, min(24 * 60, duration))
        rest = rest[:dur.start()] + rest[dur.end():]

    now_date = now.date()
    date = None
    date_explicit = False
    today_explicit = False

    wd = WEEKDAY.search(rest)
    if wd is not None:
        prefix = wd.group(1) or ''
        ch = wd.group(2)
        target = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6}.get(ch, 0)
        cand = datetime(now.year, now.month, now.day)

        def js_day(d):
            return (d.weekday() + 1) % 7  # 周日=0 … 周六=6，对齐 JS getDay

        while js_day(cand) != target:
            cand = add_days(cand, 1)
        if prefix == '下':
            cand = add_days(cand, 7)
        date = cand
        date_explicit = True
        rest = rest[:wd.start()] + rest[wd.end():]
    else:
        md = MONTH_DAY.search(rest)
        if md is not None:
            month = int(md.group(1)) if md.group(1) is not None else now.month
            day = int(md.group(2))
            if 1 <= day <= 31:
                m = max(1, min(12, month))
                try:
                    cand = datetime(now.year, m, day)
                    valid = cand.month == m and cand.day == day
                except ValueError:
                    valid = False
                if valid:
                    date = cand
                    date_explicit = True
                    rest = rest[:md.start()] + rest[md.end():]
        if date is None:
            # 取原文里最先出现的那个日期词，而不是字典里排前面的那个
            hit_word = ''
            hit_at = -1
            for word in DAY_WORDS:
                at = rest.find(word)
                if at < 0:
                    continue
                if hit_at < 0 or at < hit_at or (at == hit_at and len(word) > len(hit_word)):
                    hit_word = word
                    hit_at = at
            if hit_at >= 0:
                plus_days, period = day_word_of(hit_word)
                d = datetime(now.year, now.month, now.day) + timedelta(days=plus_days)
                date = d
                date_explicit = True
                today_explicit = plus_days == 0
                rest = rest.replace(hit_word, ' ' if period == '' else ' ' + period + ' ', 1)

    if date is not None:
        md2 = MONTH_DAY.search(rest)
        if md2 is not None:
            rest = rest[:md2.start()] + rest[md2.end():]

    times = []
    for tm in TIME_TOKEN.finditer(rest):
        raw_hour = int(tm.group(2))
        minute = minute_of(tm.group(3) or '')
        if 0 <= minute <= 59:
            prefix = tm.group(1) or ''
            times.append({'hour': to24(prefix, raw_hour), 'minute': minute,
                          'start': tm.start(), 'end': tm.end(), 'prefix': prefix})
    if len(times) == 0:
        return None

    today_date = datetime(now.year, now.month, now.day)
    start_hour = times[0]['hour']
    start_minute = times[0]['minute']
    remove_ranges = [(times[0]['start'], times[0]['end'])]
    start_base_date = date if date is not None else today_date
    for i in range(len(times) - 1):
        frm = times[i]
        to = times[i + 1]
        between_start = frm['end']
        between = rest[between_start:to['start']]
        link = RANGE_LINK.search(between)
        if link is None:
            continue
        same_period = (to['hour'] < 12 and frm['hour'] >= 12 and
                       (to['hour'] + 12) * 60 + to['minute'] > frm['hour'] * 60 + frm['minute'])
        end_hour = to['hour'] + 12 if (len(to['prefix']) == 0 and same_period) else to['hour']
        if end_hour < 0 or end_hour > 23:
            continue

        weekday_prefix = link.group(1) or ''
        weekday_char = link.group(2) or ''
        month_s = link.group(3)
        day_s = link.group(4)
        has_month_day = month_s is not None and day_s is not None
        month = int(month_s) if month_s is not None else None
        day = int(day_s) if day_s is not None else None
        day_word = link.group(5) or ''

        end_date = None
        if weekday_char:
            target = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6,
                      '日': 7, '天': 7}.get(weekday_char, 0)
            if target > 0:
                iso = (start_base_date.weekday() + 1) % 7 or 7
                ahead = (target - iso + 7) % 7
                if weekday_prefix == '下':
                    ahead += 7
                end_date = add_days(start_base_date, ahead)
        elif has_month_day:
            cand = make_date(start_base_date.year, month, day)
            if cand is not None:
                end_date = add_years_clamped(cand, 1) if cand < start_base_date else cand
        elif day_word:
            if day_word in ('今天', '今日'):
                end_date = today_date
            elif day_word in ('明天', '明日'):
                end_date = add_days(today_date, 1)
            elif day_word == '后天':
                end_date = add_days(today_date, 2)
            elif day_word == '大后天':
                end_date = add_days(today_date, 3)
            elif day_word in ('次日', '翌日', '第二天'):
                end_date = add_days(start_base_date, 1)
        if end_date is None:
            start_clock = frm['hour'] * 60 + frm['minute']
            end_clock = end_hour * 60 + to['minute']
            end_date = start_base_date if end_clock > start_clock else add_days(start_base_date, 1)

        start_dt = start_base_date.replace(hour=frm['hour'], minute=frm['minute'], second=0, microsecond=0)
        end_dt = end_date.replace(hour=end_hour, minute=to['minute'], second=0, microsecond=0)
        if end_dt <= start_dt:
            if weekday_char:
                end_dt = add_days(end_dt, 7)
            elif has_month_day:
                end_dt = add_years_clamped(end_dt, 1)
            else:
                end_dt = add_days(end_dt, 1)
        span = int((end_dt - start_dt).total_seconds() // 60)
        if span <= 0:
            continue
        duration = max(5, min(24 * 60, span))
        start_hour = frm['hour']
        start_minute = frm['minute']
        remove_ranges = [
            (frm['start'], frm['end']),
            (between_start + link.start(), between_start + link.end()),
            (to['start'], to['end']),
        ]
        break
    if start_hour < 0 or start_hour > 23 or start_minute < 0 or start_minute > 59:
        return None

    for range_start, range_end in sorted(remove_ranges, key=lambda r: -r[0]):
        rest = remove_time_with_deadline(rest, range_start, range_end)

    base_date = date if date is not None else today_date
    start = base_date.replace(hour=start_hour, minute=start_minute, second=0, microsecond=0)
    final_start = start
    if final_start < now:
        if today_explicit:
            pass
        elif not date_explicit:
            final_start = add_days(start, 1)
        elif (base_date.year == now.year and base_date.month == now.month and base_date.day == now.day):
            final_start = add_days(start, 1)
        else:
            final_start = add_years_js(start, 1)
    title = clean_title(rest, raw)
    if title is None:
        return None
    return {'title': title, 'start': final_start, 'durationMinutes': duration}


# ---------------------------------- 用例 ----------------------------------

NOW = datetime(2026, 11, 11, 23, 0)
CASES = []


def case(name):
    def deco(fn):
        CASES.append((name, fn))
        return fn
    return deco


def parsed(text):
    return quick_parse(text, NOW)


def time_of(text):
    r = parsed(text)
    assert r is not None, '应该能解析：%s' % text
    return r['start'].strftime('%Y-%m-%dT%H:%M')


def parse_first_line(text):
    for line in text.splitlines():
        trimmed = line.strip()
        if len(trimmed) < 2:
            continue
        r = quick_parse(trimmed, NOW)
        if r is not None:
            return r
    return None


# ---- 本次新增 4 条（QuickParseTest）----

@case('跨天区间 周四晚八点到周五早四点')
def _():
    text = '周四晚上八点去图书馆，待到周五早上四点'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '去图书馆', result['title']
    assert time_of(text) == '2026-11-12T20:00', time_of(text)
    assert result['durationMinutes'] == 480, result['durationMinutes']


@case('跨零点区间 今晚到明天早上')
def _():
    text = '今晚十点值班到明天早上六点'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '值班', result['title']
    assert time_of(text) == '2026-11-11T22:00', time_of(text)
    assert result['durationMinutes'] == 480, result['durationMinutes']


@case('跨天区间 周五下午到周六上午')
def _():
    text = '周五下午三点到周六上午十点开会'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '开会', result['title']
    assert time_of(text) == '2026-11-13T15:00', time_of(text)
    assert result['durationMinutes'] == 1140, result['durationMinutes']


@case('跨天区间 冒号加短横带星期')
def _():
    text = '周四20:00-周五04:00图书馆'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '图书馆', result['title']
    assert time_of(text) == '2026-11-12T20:00', time_of(text)
    assert result['durationMinutes'] == 480, result['durationMinutes']


# ---- 原有 25 条（回归；对应 5fa8194 里的 QuickParseTest）----

@case('明天下午三点交作业')
def _():
    result = parsed('明天下午三点交作业')
    assert result is not None
    assert result['title'] == '交作业'
    assert time_of('明天下午三点交作业') == '2026-11-12T15:00'
    assert result['durationMinutes'] == 15


@case('后天晚8点开会')
def _():
    assert time_of('后天晚8点开会') == '2026-11-13T20:00'


@case('明早八点半跑步')
def _():
    assert time_of('明早八点半跑步') == '2026-11-12T08:30'


@case('周五下午两点化学课')
def _():
    assert time_of('周五下午两点化学课') == '2026-11-13T14:00'


@case('带具体日期和冒号时间')
def _():
    result = parsed('11月14日 20:30 化学课')
    assert result is not None
    assert result['title'] == '化学课'
    assert time_of('11月14日 20:30 化学课') == '2026-11-14T20:30'


@case('两小时后提醒我交作业')
def _():
    result = parsed('2小时后提醒我交作业')
    assert result is not None
    assert result['title'] == '交作业'
    assert result['start'] == NOW + timedelta(hours=2)


@case('带时长的课')
def _():
    result = parsed('周四 20:30 物理课 2小时')
    assert result is not None
    assert result['title'] == '物理课'
    assert result['durationMinutes'] == 120
    assert time_of('周四 20:30 物理课 2小时') == '2026-11-12T20:30'


@case('只说了时间且已过 顺延到明天')
def _():
    assert time_of('晚上八点吃饭') == '2026-11-12T20:00'


@case('今天上午九点已过 照原文留在今天')
def _():
    assert time_of('今天上午九点开会') == '2026-11-11T09:00'


@case('中午十二点')
def _():
    assert time_of('明天中午12点吃饭') == '2026-11-12T12:00'


@case('没有时间就返回 null')
def _():
    assert parsed('交作业') is None
    assert parsed('把第三章习题做完') is None
    assert parsed('') is None


@case('多行文本取第一行能解析的')
def _():
    result = parse_first_line('老师说：\n明天下午三点交作业\n别忘了')
    assert result is not None
    assert result['title'] == '交作业'


@case('标题不会把时间词带进去')
def _():
    result = parsed('明天下午三点 开项目会')
    assert result is not None
    assert result['title'] == '开项目会'


@case('中文分钟加区间')
def _():
    text = '数学物理方法24号测试，九点五十到十一点二十五'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '数学物理方法测试'
    assert time_of(text) == '2026-11-24T09:50'
    assert result['durationMinutes'] == 95


@case('阿拉伯数字的点区间')
def _():
    text = '数学物理方法24号测试 9点50到11点25'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '数学物理方法测试'
    assert time_of(text) == '2026-11-24T09:50'
    assert result['durationMinutes'] == 95


@case('冒号加短横的区间')
def _():
    text = '数学物理方法24号测试 9:50-11:25'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '数学物理方法测试'
    assert time_of(text) == '2026-11-24T09:50'
    assert result['durationMinutes'] == 95


@case('带分字的区间')
def _():
    text = '24号 九点五十分到十一点二十五分 考试'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '考试'
    assert time_of(text) == '2026-11-24T09:50'
    assert result['durationMinutes'] == 95


@case('下午两点到四点半 终点继承下午')
def _():
    text = '明天下午两点到四点半教研'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '教研'
    assert time_of(text) == '2026-11-12T14:00'
    assert result['durationMinutes'] == 150


@case('跨零点的区间按次日算')
def _():
    result = parsed('明天22:00到01:00值班')
    assert result is not None
    assert result['durationMinutes'] == 180


@case('明晚十点之前交作业 之前不进标题 十点是晚上')
def _():
    result = parsed('明晚十点之前交数学物理方法作业')
    assert result is not None
    assert result['title'] == '交数学物理方法作业'
    assert time_of('明晚十点之前交数学物理方法作业') == '2026-11-12T22:00'


@case('期限词不算标题')
def _():
    assert parsed('明天十点前交作业')['title'] == '交作业'
    assert parsed('截止到明天下午三点交作业')['title'] == '交作业'
    assert parsed('交作业 明晚十点之前')['title'] == '交作业'
    assert parsed('十点以后去跑步')['title'] == '去跑步'


@case('前台不是期限词')
def _():
    assert parsed('明天十点去前台开会')['title'] == '去前台开会'


@case('微信群里转出来的通知 剪掉列表符号和通知标签')
def _():
    text = '·通知：大家今天下午14：05到风雨馆集合，测试俯卧撑仰卧起坐'
    result = parsed(text)
    assert result is not None
    assert result['title'] == '大家到风雨馆集合，测试俯卧撑仰卧起坐'
    assert time_of(text) == '2026-11-11T14:05'


@case('没有列表符号的通知标签也剪掉')
def _():
    assert parsed('通知：明天下午三点开会')['title'] == '开会'
    assert parsed('群公告：明天下午三点开会')['title'] == '开会'


@case('正文里的通知不算标签')
def _():
    assert parsed('明天下午三点通知大家开会')['title'] == '通知大家开会'


# ---- 本次新增 提示词 1 条（TextExtractorTest）----

PROMPT_CASE = '提示词 系统提示要求跨天时间段用开始时间并照实算时长'


def read_text_system_prompt():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    path = os.path.join(root, 'entry', 'src', 'main', 'ets', 'ai', 'TodoAiExtractor.ets')
    with open(path, 'r', encoding='utf-8') as f:
        src = f.read()
    m = re.search(r'export function textSystemPrompt\(now: number\): string \{(.*?)\n\}', src, re.S)
    body = m.group(1) if m else ''
    parts = re.findall(r"'((?:[^'\\]|\\.)*)'", body)
    return ''.join(parts).replace('\\n', '\n')


def prompt_test():
    prompt = read_text_system_prompt()
    assert '跨天 / 时间段' in prompt
    assert 'time 用**开始**时间' in prompt
    assert '20:00 到次日 04:00 → 480' in prompt


def run():
    passed = 0
    failed = []
    names = [name for name, _ in CASES]
    for name, fn in CASES:
        try:
            fn()
            passed += 1
        except Exception as e:  # noqa: BLE001 - 逐条收集失败，最后统一报
            failed.append((name, repr(e)))
    try:
        prompt_test()
        passed += 1
    except Exception as e:  # noqa: BLE001
        failed.append((PROMPT_CASE, repr(e)))

    total = passed + len(failed)
    for name, err in failed:
        print('FAIL:', name, '->', err)
    print('用例：解析 %d 条（新增 4 + 旧回归 25）+ 提示词 1 条' % len(names))
    print('PASS %d/%d' % (passed, total))
    return 0 if not failed else 1


if __name__ == '__main__':
    raise SystemExit(run())
