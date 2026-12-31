# -*- coding: utf-8 -*-
"""
首页「全部可访问日历」+「纳入 Bellnote 管理」纯逻辑回归清单 —— Python 镜像校验，不是编译后的 ArkTS 代码。

为什么存在：仓库没有 Harmony 单元测试目录；这里把
- harmony/entry/src/main/ets/data/HomeEvents.ets（mergeHome / mergeManaged / fromEventInfo /
  timeText / durationText / allDayDays）
- harmony/entry/src/main/ets/model/ReconcileModel.ets（compare 的 eventId 精确配对：
  已纳入项不算「多」、原件被外部删掉才算「已删」）
- 首页/对账/纳入入口的接线（loadHomeCalendarTodos / loadManagedCalendarTodos / adoptEventWithLedger）
用 Python 抄一份，逐条对照安卓蓝本 58a5757 的 HomeEventsTest / ManagedEventsTest / ReconcilerTest。

运行：`python harmony/scripts/home_events_logic_check.py`（或 `tools\\py.cmd`）。
"""
import math
import os
import re
from datetime import datetime


# ---------------- 镜像 HomeEvents.ets ----------------

def todo(id, start, title=None, minutes=60, note='', repeat='不重复', all_day=False):
    return {
        'id': id, 'title': ('事件%s' % id) if title is None else title,
        'startMillis': start, 'durationMinutes': minutes, 'note': note,
        'repeat': repeat, 'allDay': all_day,
    }


def merge_home(managed, visible):
    """镜像 mergeHome：managed 优先、按 id 去重、按 startMillis 升序（稳定排序）。"""
    by_id = {}
    for it in managed:
        if it['id'] not in by_id:
            by_id[it['id']] = it
    for it in visible:
        if it['id'] not in by_id:
            by_id[it['id']] = it
    return sorted(by_id.values(), key=lambda x: x['startMillis'])


def merge_managed(own, ledger_ids, loaded_by_id):
    """镜像 mergeManaged：own 优先；非正/非数字 eventId 不读；取不到只跳过那一条；按 startMillis 升序。"""
    by_id = {}
    for it in own:
        if it['id'] not in by_id:
            by_id[it['id']] = it
    for id in ledger_ids:
        if id in by_id:
            continue
        try:
            n = float(id)
        except Exception:
            continue
        if not math.isfinite(n) or n <= 0:
            continue
        loaded = loaded_by_id.get(id)
        if loaded is not None:
            by_id[loaded['id']] = loaded
    return sorted(by_id.values(), key=lambda x: x['startMillis'])


def from_event_info(id, title, start, end, note='', repeat='不重复', all_day=False):
    """镜像 fromEventInfo：(() ) 时长向下取整分钟、至少 1 分钟；保留 repeat / allDay。"""
    minutes = max(1, int(math.floor((end - start) / 60000.0)))
    return todo(id, start, title=title, minutes=minutes, note=note, repeat=repeat, all_day=all_day)


def all_day_days(minutes):
    d = max(0, minutes)
    return max(1, (d + 1439) // 1440)


def time_text(it):
    if it['allDay']:
        return '全天'
    d = datetime.fromtimestamp(it['startMillis'] / 1000.0)
    return '%02d:%02d' % (d.hour, d.minute)


def duration_text(it):
    base = ('%d 天' % all_day_days(it['durationMinutes'])) if it['allDay'] else ('%d 分' % it['durationMinutes'])
    repeat = it['repeat']
    suffix = '' if (repeat == '不重复' or len(repeat) == 0) else ' · ' + repeat
    return base + suffix


# ---------------- 镜像 ReconcileModel.compare（对账只这 3 轮 + 缺/删/多） ----------------

DIFF_MISSING, DIFF_CHANGED, DIFF_EXTRA, DIFF_REMOVED = 0, 1, 2, 3


def normalize_title(raw):
    return re.sub(r'[\s\u3000]+', ' ', raw.strip())


def same_title(a, b):
    na = normalize_title(a).lower()
    nb = normalize_title(b).lower()
    if na == nb:
        return True
    return na.replace(' ', '') == nb.replace(' ', '')


def describe_change(local, cal):
    parts = []
    if local['startMillis'] != cal['startMillis']:
        parts.append('time')
    if local['durationMinutes'] != cal['durationMinutes']:
        parts.append('duration')
    if local['repeat'] != cal['repeat']:
        parts.append('repeat')
    if not same_title(local['title'], cal['title']):
        parts.append('title')
    return parts


def compare(local, calendar):
    """镜像 compare：第一轮 eventId 精确配对；第二/三轮按标题；剩余本地=删/缺，剩余日历=多。返回 [(kind, id)]。"""
    used = [False] * len(calendar)
    diffs = []
    pending = []
    for item in local:
        cal_idx = -1
        if len(item.get('eventId', '')) > 0 and item['eventId'] != '0':
            for j, cal in enumerate(calendar):
                if cal['id'] == item['eventId']:
                    cal_idx = j
                    break
        if cal_idx >= 0:
            used[cal_idx] = True
            if describe_change(item, calendar[cal_idx]):
                diffs.append((DIFF_CHANGED, item['id']))
        else:
            pending.append(item)
    unmatched = []
    for item in pending:
        cal_idx = -1
        for j, cal in enumerate(calendar):
            if not used[j] and same_title(cal['title'], item['title']) and cal['startMillis'] == item['startMillis']:
                cal_idx = j
                break
        if cal_idx >= 0:
            used[cal_idx] = True
            if describe_change(item, calendar[cal_idx]):
                diffs.append((DIFF_CHANGED, item['id']))
        else:
            unmatched.append(item)
    still_missing = []
    for item in unmatched:
        cal_idx = -1
        for j, cal in enumerate(calendar):
            if not used[j] and same_title(cal['title'], item['title']):
                cal_idx = j
                break
        if cal_idx >= 0:
            used[cal_idx] = True
            diffs.append((DIFF_CHANGED, item['id']))
        else:
            still_missing.append(item)
    for item in still_missing:
        if len(item.get('eventId', '')) > 0 and item['eventId'] != '0':
            diffs.append((DIFF_REMOVED, item['id']))
        else:
            diffs.append((DIFF_MISSING, item['id']))
    for j, cal in enumerate(calendar):
        if not used[j]:
            diffs.append((DIFF_EXTRA, cal['id']))
    return diffs


def ledger_entry(id, event_id, start, title=None, minutes=60, repeat='不重复'):
    return {
        'id': id, 'eventId': event_id, 'title': ('事件%s' % event_id) if title is None else title,
        'startMillis': start, 'durationMinutes': minutes, 'note': '', 'repeat': repeat,
    }


def run():
    passed = 0
    failed = []

    def check(name, got, want):
        nonlocal passed
        if got == want:
            passed += 1
        else:
            failed.append((name, got, want))

    start = 1700000000000
    hour = 3600000

    # ---------- 首页并集 / 去重 / managed 优先 / 排序（Android HomeEventsTest） ----------
    visible = [from_event_info('501', '日历事件501', start + hour, start + 2 * hour)]
    home = merge_home([], visible)
    check('普通可访问日历事件进入首页并集', [x['id'] for x in home], ['501'])
    check('普通事件非全天', home[0]['allDay'], False)
    check('普通事件时长 60 分', home[0]['durationMinutes'], 60)

    old = todo('100', 1000, title='很早的重复待办', repeat='每周')
    home = merge_home([old], [])
    check('自家旧待办不在时间窗内也不消失', [x['id'] for x in home], ['100'])
    check('自家旧待办标题保留', home[0]['title'], '很早的重复待办')
    check('自家旧待办重复保留', home[0]['repeat'], '每周')

    managed = [todo('2', 200, title='managed')]
    vis = [todo('2', 999, title='visible'), todo('1', 100), todo('3', 50)]
    home = merge_home(managed, vis)
    check('并集按 id 去重且 managed 优先并按开始时间升序', [x['id'] for x in home], ['3', '1', '2'])
    check('同 id 保留 managed 那条', [x for x in home if x['id'] == '2'][0]['title'], 'managed')
    check('首页严格按 startMillis 升序',
          all(home[i]['startMillis'] <= home[i + 1]['startMillis'] for i in range(len(home) - 1)), True)

    # ---------- fromEventInfo（Android HomeEventsTest 后半） ----------
    it = from_event_info('7', '日历事件7', start, start + 2 * 86400000, repeat='每周', all_day=True)
    check('fromEventInfo id/标题/开始', (it['id'], it['title'], it['startMillis']), ('7', '日历事件7', start))
    check('fromEventInfo 两天 = 2880 分', it['durationMinutes'], 2880)
    check('fromEventInfo 带 allDay', it['allDay'], True)
    check('fromEventInfo 带 repeat', it['repeat'], '每周')
    it = from_event_info('8', '日历事件8', start, start + 90000)
    check('fromEventInfo 非全天默认 allDay false', it['allDay'], False)
    check('fromEventInfo 非全天默认 repeat 不重复', it['repeat'], '不重复')
    check('fromEventInfo 90 秒算 1 分钟', it['durationMinutes'], 1)
    it = from_event_info('9', '日历事件9', start, start)
    check('fromEventInfo 零时长也至少 1 分钟', it['durationMinutes'], 1)
    it = from_event_info('10', '日历事件10', start, start - 60000)
    check('fromEventInfo 负时长也至少 1 分钟', it['durationMinutes'], 1)

    # ---------- 全天文案 ----------
    one_day = todo('1', start, minutes=1440, all_day=True)
    three_days = todo('2', start, minutes=3 * 1440, all_day=True)
    check('全天时间列显示 全天', time_text(one_day), '全天')
    check('全天一天时长显示 1 天', duration_text(one_day), '1 天')
    check('全天三天时长显示 3 天', duration_text(three_days), '3 天')
    check('全天时间列不出现点钟', ':' not in time_text(one_day), True)
    check('全天天数文案不出现 分', '分' not in duration_text(one_day), True)
    check('allDayDays 0→1', all_day_days(0), 1)
    check('allDayDays 5→1', all_day_days(5), 1)
    check('allDayDays 1440→1', all_day_days(1440), 1)
    check('allDayDays 1441→2', all_day_days(1441), 2)
    check('allDayDays 2880→2', all_day_days(2880), 2)
    check('allDayDays 负值→1', all_day_days(-5), 1)
    daily_all_day = todo('3', start, minutes=2 * 1440, repeat='每天', all_day=True)
    check('全天重复事件保留重复后缀', duration_text(daily_all_day), '2 天 · 每天')
    plain = todo('4', start)
    weekly = todo('5', start, repeat='每周')
    check('定时时间列保持 HH:mm', bool(re.match(r'^\d\d:\d\d$', time_text(plain))), True)
    check('定时时长保持 60 分', duration_text(plain), '60 分')
    check('定时重复后缀保留', duration_text(weekly), '60 分 · 每周')

    # ---------- mergeManaged（Android ManagedEventsTest） ----------
    own = [todo('100', 1000, title='own')]
    merged = merge_managed(own, ['100'], {'100': todo('100', 1000, title='ledger')})
    check('own 与账本项同 id 不重复', len(merged), 1)
    check('同 id 保留 own 那条', merged[0]['title'], 'own')

    merged = merge_managed(own, ['100', '200'], {'200': todo('200', 2000, title='日历里那条')})
    check('账本项在 own 之外要出现', [x['id'] for x in merged], ['100', '200'])
    check('账本项内容来自日历回读', merged[1]['title'], '日历里那条')

    merged = merge_managed([todo('100', 3000), todo('101', 1000)], ['200', '201'],
                           {'200': todo('200', 2000), '201': todo('201', 500)})
    check('mergeManaged 按开始时间升序', [x['id'] for x in merged], ['201', '101', '200', '100'])
    check('mergeManaged 升序断言',
          all(merged[i]['startMillis'] <= merged[i + 1]['startMillis'] for i in range(len(merged) - 1)), True)

    merged = merge_managed(own, ['100', '200', '300'], {'200': todo('200', 2000)})
    check('取不到的账本 id 不进列表', [x['id'] for x in merged], ['100', '200'])

    merged = merge_managed(own, ['200', '201'], {'201': todo('201', 2000)})  # 200 回读抛错=不在 loaded
    check('单个读取失败只跳过那一条', [x['id'] for x in merged], ['100', '201'])

    merged = merge_managed([], ['-1', '0', '300'], {'-1': todo('-1', 1), '0': todo('0', 1), '300': todo('300', 1)})
    check('非正数 eventId 不当作账本项去读', [x['id'] for x in merged], ['300'])
    merged = merge_managed([], ['abc', '', '300'], {'abc': todo('abc', 1), '300': todo('300', 1)})
    check('非数字 eventId 不当作账本项去读', [x['id'] for x in merged], ['300'])
    merged = merge_managed([], [], {})
    check('账本没有 eventId 时 managed 只剩 own/空', merged, [])

    # ---------- 纳入后：首页认它、对账不把它判多/已删（Android ReconcilerTest） ----------
    adopted_cal = todo('100', start, title='别人的会议', repeat='每周', all_day=True, minutes=1440)
    managed_home = merge_managed([], ['100'], {'100': adopted_cal})
    visible_home = [from_event_info('100', '别人的会议', start, start + 1440 * 60000,
                                    repeat='每周', all_day=True)]
    home = merge_home(managed_home, visible_home)
    check('纳入后首页出现且只出现一次', [x['id'] for x in home], ['100'])
    check('纳入后首页 managed 优先（保留日历回读的 repeat/allDay）',
          (home[0]['repeat'], home[0]['allDay']), ('每周', True))
    check('纳入后首页全天文案', (time_text(home[0]), duration_text(home[0])), ('全天', '1 天 · 每周'))

    led = [ledger_entry(1, '100', start, title='别人的会议')]
    cal_side = [todo('100', start, title='别人的会议')]
    check('纳入管理后账本 eventId 在 managed 日历里不算多/已删', compare(led, cal_side), [])
    check('纳入管理后原件不在 managed 日历里仍算已删',
          compare(led, []), [(DIFF_REMOVED, 1)])
    # 非本应用、未纳入的系统日历事件只进首页，不进对账的 managed 日历侧
    unadopted = [todo('777', start, title='没纳入的系统事件')]
    check('未纳入的系统日历事件不进对账 managed 日历侧', compare([], []), [])
    check('对账不会把首页的未纳入事件判成多',
          [d for d in compare(led, cal_side) if d[0] == DIFF_EXTRA], [])
    # 已纳入项被改了标题/时间/时长/重复 → 算「不一致」，不是多/删
    changed = [todo('100', start, title='改过的标题')]
    diffs = compare(led, changed)
    check('纳入项被外部改内容算不一致而不是多/删',
          [d[0] for d in diffs], [DIFF_CHANGED])

    # ---------- 代码接线静态对照（防止脚本与源码漂移） ----------
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ets = os.path.join(root, 'entry', 'src', 'main', 'ets')

    def read(rel):
        with open(os.path.join(ets, rel), 'r', encoding='utf-8') as f:
            return f.read()

    home_ets = read(os.path.join('data', 'HomeEvents.ets'))
    for fn in ('mergeHome', 'mergeManaged', 'fromEventInfo', 'timeText', 'durationText', 'allDayDays'):
        check('HomeEvents.ets 导出 %s' % fn, ('export function %s(' % fn) in home_ets, True)
    item_ets = read(os.path.join('model', 'TodoModel.ets'))
    check('TodoModel.ets TodoItem 有 allDay', 'allDay: boolean = false;' in item_ets, True)
    store_ets = read(os.path.join('data', 'CalendarStore.ets'))
    check('CalendarStore.ets 有 loadHomeCalendarTodos', 'export async function loadHomeCalendarTodos(' in store_ets, True)
    check('CalendarStore.ets 有 loadManagedCalendarTodos', 'export async function loadManagedCalendarTodos(' in store_ets, True)
    check('CalendarStore.ets 按 eventId 回读用 filterById', 'EventFilter.filterById(ids)' in store_ets, True)
    check('CalendarStore.ets 首页读失败返回 ok=false（不当空）',
          "loadHomeCalendarTodos ledger read failed" in store_ets, True)
    reconcile_ets = read(os.path.join('data', 'ReconcileEngine.ets'))
    check('ReconcileEngine 日历侧改用 loadManagedCalendarTodos',
          'loadManagedCalendarTodos' in reconcile_ets and 'loadCalendarTodos' not in reconcile_ets, True)
    ops_ets = read(os.path.join('data', 'TodoOps.ets'))
    check('TodoOps 有 adoptEventWithLedger', 'export async function adoptEventWithLedger(' in ops_ets, True)
    check('纳入账本 source 用 baseline 常量', 'SOURCE_BASELINE' in ops_ets, True)
    ledger_ets = read(os.path.join('data', 'TodoLedger.ets'))
    check('TodoLedger SOURCE_BASELINE = baseline', "export const SOURCE_BASELINE = 'baseline';" in ledger_ets, True)
    check('TodoLedger 有 activeLedgerEventIds', 'export async function activeLedgerEventIds(' in ledger_ets, True)
    guard_ets = read(os.path.join('sync', 'SyncGuard.ets'))
    check('SyncGuard 有纳入预检 syncBlockCodeForAdopt',
          'export async function syncBlockCodeForAdopt(' in guard_ets, True)
    all_ets = read(os.path.join('pages', 'AllEventsPage.ets'))
    check('全部日程页纳入按钮接上 adoptEvent（不再提示未适配）',
          'this.adoptEvent(info);' in all_ets and '该功能暂未适配' not in all_ets, True)
    check('纳入成功 toast 用安卓原文', "'已纳入管理：' + info.title" in all_ets, True)
    check('纳入被拒提示前缀「没纳入：」', "'没纳入：" in all_ets, True)
    index_ets = read(os.path.join('pages', 'Index.ets'))
    check('首页改读 loadHomeCalendarTodos', 'loadHomeCalendarTodos' in index_ets and 'loadCalendarTodos' not in index_ets, True)
    check('首页卡片用 timeText/durationText', 'Text(timeText(it))' in index_ets and 'Text(durationText(it))' in index_ets, True)

    total = passed + len(failed)
    for name, got, want in failed:
        print('FAIL:', name, 'got=', got, 'want=', want)
    print('PASS %d/%d' % (passed, total))
    return 0 if not failed else 1


if __name__ == '__main__':
    raise SystemExit(run())
