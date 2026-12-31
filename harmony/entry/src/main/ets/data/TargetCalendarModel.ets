/**
 * 目标日历偏好（calendar_id）的纯解析。
 * 不 import 任何系统 API；CalendarStore 负责 preferences 读写与日历列表。
 *
 * 三态约定：
 * - ok=true, id=0：读盘正常且从未设置过（缺省/显式 0）→ 新待办可按原逻辑用默认日历；
 * - ok=true, id>0：有效的正数日历 id；
 * - ok=false：读失败或值不合法（含旧版本残留的 -1、其它负数、小数、非数字/字符串）→ fail-closed。
 */
export class TargetCalendarPrefState {
  ok: boolean = false;
  id: number = 0;
}

export function parseTargetCalendarPref(v: Object | null | undefined): TargetCalendarPrefState {
  const out = new TargetCalendarPrefState();
  if (typeof v === 'number') {
    const n = v as number;
    if (Number.isFinite(n) && Math.floor(n) === n && n >= 0) {
      out.ok = true;
      out.id = n;
      return out;
    }
    out.ok = false;
    return out;
  }
  if (typeof v === 'string') {
    const s = v as string;
    if (s.length > 0) {
      const n = Number(s);
      if (Number.isFinite(n) && n >= 0 && Math.floor(n) === n) {
        out.ok = true;
        out.id = n;
        return out;
      }
    }
  }
  out.ok = false;
  return out;
}
