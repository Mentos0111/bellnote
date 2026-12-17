# -*- coding: utf-8 -*-
"""
对账返工（9e84477 的两个阻塞）纯逻辑回归清单 —— Python 镜像校验，不是编译后的 ArkTS 代码。

为什么存在：仓库没有 Harmony 单元测试目录，真机失败注入/坏账本模拟的步骤写在回执里；
这里把 `TodoLedger.ets::loadLedger` 的强校验规则和 `TodoOps.ets` 的 pending 收尾规则
用 Python 抄一份，作为改规则时快速对照的清单。真机证据：harmony/evidence/227–239。

运行：`python harmony/scripts/reconcile_rework_logic_check.py`（或 `tools\\py.cmd`）。
"""
import json
import math


LEDGER_NUMBER_FIELDS = ['id', 'startMillis', 'durationMinutes', 'createdAt', 'updatedAt']
LEDGER_STRING_FIELDS = ['title', 'note', 'repeat', 'eventId', 'source']


def load_ledger(raw):
    """镜像 loadLedger：空串=从未写过 → []；结构不对/含 null/缺字段/类型不对 → None（整份读失败）。"""
    if raw is None or raw == '':
        return []
    try:
        parsed = json.loads(raw)
    except Exception:
        return None
    if not isinstance(parsed, list):
        return None
    out = []
    for s in parsed:
        if not isinstance(s, dict):
            return None
        for k in LEDGER_NUMBER_FIELDS:
            v = s.get(k)
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
                return None
        for k in LEDGER_STRING_FIELDS:
            if not isinstance(s.get(k), str):
                return None
        out.append(dict(s))
    return out


def baseline_state(raw):
    """镜像三态 baselineDone：缺失 → False（未做过首次对账）；非布尔/读失败 → None（整轮报错）。"""
    if raw is None:
        return False
    if raw is True or raw is False:
        return raw
    return None


def row(**kw):
    base = {'id': 1, 'title': 't', 'startMillis': 1000, 'durationMinutes': 60, 'note': '',
            'repeat': '不重复', 'eventId': '10', 'source': 'manual', 'createdAt': 1, 'updatedAt': 1}
    base.update(kw)
    return base


def run():
    passed = 0
    failed = []
    def check(name, got, want):
        nonlocal passed
        if got == want:
            passed += 1
        else:
            failed.append((name, got, want))

    good = json.dumps([row()], ensure_ascii=False)
    # --- 阻塞 2：账本 JSON 强校验 ---
    check('empty string = never written', load_ledger(''), [])
    check('empty array = empty ledger', load_ledger('[]'), [])
    check('valid one row', len(load_ledger(good) or []), 1)
    check('{} is not array -> null', load_ledger('{}'), None)
    check('{"} syntax error -> null', load_ledger('{"}'), None)
    check('[null] -> null (not [])', load_ledger('[null]'), None)
    check('[null, valid] -> null (never skip null)', load_ledger('[null,' + good[1:]), None)
    check('[valid, {}] -> null', load_ledger('[' + good[1:-1] + ',{}]'), None)
    check('missing title -> null', load_ledger('[{"id":1}]'), None)
    check('id as string -> null', load_ledger(json.dumps([row(id='1')])), None)
    check('title as number -> null', load_ledger(json.dumps([row(title=5)])), None)
    check('eventId as number -> null', load_ledger(json.dumps([row(eventId=5)])), None)
    check('note missing -> null', load_ledger(json.dumps([{k: v for k, v in row().items() if k != 'note'}])), None)
    check('number as bool -> null', load_ledger(json.dumps([row(startMillis=True)])), None)
    # --- baseline 三态 ---
    check('baseline missing -> False', baseline_state(None), False)
    check('baseline true', baseline_state(True), True)
    check('baseline false', baseline_state(False), False)
    check('baseline bad type -> None (whole round error)', baseline_state('true'), None)

    # --- 阻塞 1：pending 收尾状态机（镜像 TodoOps 的 add 路径）---
    # 日历 add 成功、账本 save 失败：必须留 pending；此时对账必须被 pending 拦住（不出差异、不给修复）
    calendar = []            # 本应用事件：{id, identifier, title}
    ledger = []
    pending = []             # TodoOp：kind add / identifier / newId / calendarDone
    def save_ledger(ok):
        return ok
    def add_flow(ledger_ok):
        op = {'op': 'add', 'identifier': 'bellnote-add-1', 'newId': '', 'calendarDone': False,
              'item': {'id': '', 'title': 'ReworkFail1', 'startMillis': 1000, 'durationMinutes': 60,
                       'note': '', 'repeat': '不重复'}}
        pending.append(op)
        calendar.append({'id': '297', 'identifier': op['identifier'], 'title': 'ReworkFail1',
                         'startMillis': 1000, 'durationMinutes': 60, 'note': '', 'repeat': '不重复'})
        op['newId'] = '297'
        op['calendarDone'] = True
        if save_ledger(ledger_ok):
            ledger.append(dict(op['item'], eventId='297'))
            pending.remove(op)
            return (True, False)
        return (False, True)   # ok=False, calendarWritten=True -> 明确报错，不得 toast 成功

    check('ledger fail -> explicit error with calendarWritten', add_flow(False), (False, True))
    check('ledger fail -> pending kept', len(pending), 1)
    check('ledger fail -> ledger still old (stale)', ledger, [])
    # 对账前：recover 仍然失败 → 整轮报错，不算差异
    check('pending present -> reconcile blocked (no diffs/buttons)', len(pending) > 0, True)
    # 账本恢复后：启动/进对账时按 identifier 找回事件、回填 eventId、清 pending
    recovered = 0
    while pending:
        op = pending[0]
        ev = next((e for e in calendar if e['identifier'] == op['identifier']), None)
        if ev is not None and save_ledger(True):
            ledger.append(dict(op['item'], eventId=ev['id']))
            pending.pop(0)
            recovered += 1
        else:
            break
    check('startup recovery found by identifier and attached eventId', (recovered, ledger[0]['eventId']), (1, '297'))
    check('pending cleared after recovery', pending, [])
    # 回收后比对：ledger 的 eventId 与日历 id 一致 -> 无差异（不会把合法待办判成多/已删）
    check('after recovery ledger/calendar consistent', ledger[0]['eventId'], calendar[0]['id'])
    # ledgerAfterUpdate 找不到行不能默默成功：返回 NOT_FOUND（2），由调用方显式补记新行
    LEDGER_WRITE_NOT_FOUND = 2
    def ledger_after_update(ledger_rows, old_event_id):
        return 1 if any(r['eventId'] == old_event_id for r in ledger_rows) else LEDGER_WRITE_NOT_FOUND
    check('ledgerAfterUpdate oldEventId missing -> NOT_FOUND (not silent true)',
          ledger_after_update([], '297'), LEDGER_WRITE_NOT_FOUND)
    check('ledgerAfterUpdate oldEventId present -> OK',
          ledger_after_update([{'eventId': '297'}], '297'), 1)

    total = passed + len(failed)
    for name, got, want in failed:
        print('FAIL:', name, 'got=', got, 'want=', want)
    print('PASS %d/%d' % (passed, total))
    return 0 if not failed else 1


if __name__ == '__main__':
    raise SystemExit(run())
