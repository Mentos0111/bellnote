#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""3.22.4 管理日历：静态接线核对（只查源码里的关键口径，不执行 ArkTS，不是单测/真机证据）。

覆盖：所有可访问日历的 own 事件读取、按事件所属日历更新、目标日历选择与新建、纳入/编辑保留
repeat/allDay、全天入账、对账/同步删除走全部可访问日历。
"""
import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ETS = os.path.join(ROOT, "harmony", "entry", "src", "main", "ets")
checks = []


def read(rel):
    return io.open(os.path.join(ETS, rel), encoding="utf-8").read()


def check(name, ok):
    checks.append((name, bool(ok)))


cal = read("data/CalendarStore.ets")
all_ev = read("pages/AllEventsPage.ets")
index = read("pages/Index.ets")
settings = read("pages/SettingsPage.ets")
recon = read("data/ReconcileEngine.ets")
sync = read("sync/SyncEngine.ets")
model = read("model/ReconcileModel.ets")
ledger = read("data/TodoLedger.ets")


def fn_body(src, marker):
    i = src.find(marker)
    if i < 0:
        return ""
    j = src.find("\n}\n", i)
    return src[i:j if j > 0 else len(src)]


upd = fn_body(cal, "export async function updateCalendarTodo(")
add = fn_body(cal, "export async function addCalendarTodo(")
own = fn_body(cal, "async function loadOwnEvents(")
recon_p = fn_body(cal, "async function reconcilePending(")
build = fn_body(cal, "function buildEvent(")
create_cal = fn_body(cal, "export async function createLocalTodoCalendar(")

check("updateCalendarTodo 不再固定默认日历", "getDefaultCalendar(" not in upd)
check("updateCalendarTodo 用 locateEventCalendar 找事件所属日历", "locateEventCalendar(ctx, numId)" in upd)
check("updateCalendarTodo 全天只升不降（原事件全天或 item.allDay=true 都写全天）",
      "const keepAllDay = prevAllDay || item.allDay;" in upd and "buildEvent(item, reminders, numId, undefined, keepAllDay)" in upd)
check("updateCalendarTodo 核对只读事件所属日历", "findEventInCalendar(cal, numId)" in upd and "loadOwnEvents(ctx)" not in upd)
check("清重复重建在同一本日历且沿用只升不降的全天值",
      "cal.addEvent(buildEvent(item, reminders, undefined, newIdentifier, keepAllDay))" in upd)
check("重建旧事件核对只读同一本日历", "const r2 = await findEventInCalendar(cal, numId);" in upd)
resolve_rc = fn_body(cal, "async function resolveTargetCalendar(")
check("addCalendarTodo 用目标日历解析", "const target = await resolveTargetCalendar(ctx);" in add and "getDefaultCalendar(ctx)" not in add)
check("目标日历读取 calendar_id 同名键", "TARGET_CALENDAR_KEY = 'calendar_id'" in cal)
check("目标日历读盘失败 fail-closed", "reason = 'target-pref-unreadable'" in resolve_rc and "out.ok = false" in fn_body(cal, "async function readTargetCalendarState("))
check("目标日历列表读失败 fail-closed", "reason = 'target-calendar-list-failed'" in resolve_rc)
check("目标日历已不存在 fail-closed（不静默写默认）", "reason = 'target-calendar-missing'" in resolve_rc)
check("目标日历解析失败时 add 返回失败", "if (!target.ok || target.cal === null)" in add)
check("设置页目标日历异常如实提示", "目标日历要重选" in settings and "targetOk" in cal)
check("own 事件跨全部可访问日历读", "getAllCalendars()" in own and "cals[c].getEvents(filter, keys)" in own)
check("own 事件某一本读失败整轮 false", "return new EventsResult(false, []);" in own)
check("pending 重建跨日历删旧", "deleteAccessibleEvent(ctx, p.oldId.toString())" in recon_p)
check("buildEvent 写 isAllDay 并允许原值覆盖", "ev.isAllDay = allDayOverride === undefined ? item.allDay : allDayOverride;" in build)
check("listAccessibleCalendars 返回 ids 与 selectedId", "ids: number[] = [];" in cal and "selectedId: number = -1;" in cal and "res.ids.push(all[i].id);" in cal)
check("创建本地日历设为目标", "setTargetCalendar(ctx, all[i].id)" in create_cal and "setTargetCalendar(ctx, created.id)" in create_cal)

check("全部日程编辑预填 floor", "Math.floor((info.endMillis - info.startMillis) / 60000)" in all_ev)
check("全部日程显示 floor", "Math.max(0, Math.floor((info.endMillis - info.startMillis) / 60000))" in all_ev)
check("全部日程编辑传 repeat+allDay", "new TodoItem(info.id, info.title, info.startMillis, minutes, info.note, info.repeat, info.allDay)" in all_ev)
check("纳入传 repeat+allDay", "new TodoItem(info.id, info.title, info.startMillis, minutes, info.note, info.repeat, info.allDay)" in fn_body(all_ev, "private async adoptEvent("))
check("纳入仍写 source=baseline 且不改日历内容", "adoptEventWithLedger(ctx, item)" in all_ev and "record" not in fn_body(all_ev, "private async adoptEvent("))

check("Index 有 editAllDay 状态", "@State editAllDay: boolean = false;" in index)
check("打开已有日程回填 allDay", "this.editAllDay = item.allDay;" in fn_body(index, "private openEditExisting("))
check("保存已有日程带 allDay", "new TodoItem(this.editExistingId, titleText, this.editStartMillis, duration, note, repeat,\n          this.editAllDay)" in index)
check("新建日程不复用旧 allDay", "this.editAllDay = false;" in index)

check("设置页目标日历行可点", "this.chooseCalendarTarget();" in fn_body(settings, "calendarTargetRow()"))
check("设置页列出全部可访问日历可选", "const r = await listAccessibleCalendars(ctx);" in settings and "ActionSheet.show({" in settings)
check("设置页选中写 setTargetCalendar", "await setTargetCalendar(ctx, id)" in settings)
check("设置页显示选中项而非全部拼接", "this.calendarTargetText = idx >= 0 ? r.labels[idx] : r.labels[0];" in settings)
check("设置页 hint 说明新待办写到选中", "新待办写到选中的这个" in settings)

check("账本条目有 allDay", "allDay: boolean = false;" in model and "this.allDay);" in model)
check("账本老数据缺 allDay 兼容", "s.allDay !== undefined && typeof s.allDay !== 'boolean'" in ledger and "e.allDay = s.allDay === true;" in ledger)
check("账本写入保存 allDay", "e.allDay = item.allDay;" in ledger)

check("对账清理多余删全部可访问日历", "deleteTodoWithLedgerCore(ctx, diff.calendar.id, true)" in recon)
check("同步两处删除同步副本走全部可访问日历", sync.count("deleteTodoWithLedgerCore(this.ctx, entry.eventId, true)") == 2)

ok = sum(1 for _, v in checks if v)
for name, v in checks:
    if not v:
        print("FAIL: " + name)
print("PASS %d/%d（静态接线核对，不是 ArkTS 单测/真机证据）" % (ok, len(checks)))
sys.exit(0 if ok == len(checks) else 1)
