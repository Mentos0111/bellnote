/**
 * 「重建清重复」pending（pendingReplace 偏好）的纯逻辑：三态读取判定 + 写回条件。
 * 不 import 任何系统 API，CalendarStore 负责真正的 preferences 读写；这里只决定「读失败时不许写回」。
 *
 * 约定（鸿蒙易错清单第 1 条：读失败 ≠ 空）：
 * - 读/解析失败 → ok=false，调用方不能当成「没有 pending」，也不能拿空列表覆盖旧记录；
 * - 读成功且为空 → ok=true、list=[]，按原行为无事可做；
 * - 读成功 → 原过滤/追加/写回行为不变。
 */

/** 一次「清掉重复规则」的重建操作；先落盘再建新，崩溃/失败后下次加载按它收尾（保证最后只有一份）。 */
export class PendingReplace {
  oldId: number = 0;
  newIdentifier: string = '';
}

/** pending 读取结果：ok=false 表示读/解析失败（不能当空列表）。 */
export class PendingLoadResult {
  ok: boolean = false;
  list: PendingReplace[] = [];

  constructor(ok: boolean, list: PendingReplace[]) {
    this.ok = ok;
    this.list = list;
  }
}

/**
 * 把偏好里的原始字符串解析成三态结果（纯函数，不碰 preferences）。
 * - 缺失 / 空串：从未写过 pending → 成功空列表；
 * - 合法 JSON 数组：成功，原样返回；
 * -  JSON 解析失败或不是数组（含 'null' / '{}' / 数字等）：失败，绝不折成空列表。
 */
export function parsePendingRaw(raw: string | null | undefined): PendingLoadResult {
  if (raw === null || raw === undefined || raw.length === 0) {
    return new PendingLoadResult(true, []);
  }
  try {
    const parsed = JSON.parse(raw) as PendingReplace[];
    if (!Array.isArray(parsed)) {
      return new PendingLoadResult(false, []);
    }
    return new PendingLoadResult(true, parsed);
  } catch (e) {
    return new PendingLoadResult(false, []);
  }
}

/** 收尾用：读失败返回 null（放弃本轮）；成功返回待收尾列表（可能为空数组）。 */
export function pendingReconcileList(load: PendingLoadResult): PendingReplace[] | null {
  if (!load.ok) {
    return null;
  }
  return load.list;
}

/** 过滤掉指定 newIdentifier 的记录（纯函数，不修改入参）。 */
export function filterPendingList(list: PendingReplace[], newIdentifier: string): PendingReplace[] {
  const rest: PendingReplace[] = [];
  for (let i = 0; i < list.length; i++) {
    if (list[i].newIdentifier !== newIdentifier) {
      rest.push(list[i]);
    }
  }
  return rest;
}

/** 追加一条待收尾记录（纯函数，不修改入参）。 */
export function appendPendingList(list: PendingReplace[], oldId: number,
  newIdentifier: string): PendingReplace[] {
  const next: PendingReplace[] = [];
  for (let i = 0; i < list.length; i++) {
    next.push(list[i]);
  }
  const pr = new PendingReplace();
  pr.oldId = oldId;
  pr.newIdentifier = newIdentifier;
  next.push(pr);
  return next;
}

/**
 * 移除一条 pending 并写回：**读失败时不调用 save**（保留原 pending），返回 false；
 * 读成功才按原行为过滤后写回，返回值就是 save 的结果（save 失败返回 false，不吞）。
 */
export async function commitPendingRemoval(load: PendingLoadResult, newIdentifier: string,
  save: (list: PendingReplace[]) => Promise<boolean>): Promise<boolean> {
  if (!load.ok) {
    return false;
  }
  const rest = filterPendingList(load.list, newIdentifier);
  return await save(rest);
}

/**
 * 读旧 pending → 追加一条新记录 → 写回：**读失败时不调用 save**，返回 false；
 * 读成功才写回，返回值就是 save 的结果（save 失败返回 false，不吞）。
 */
export async function commitPendingAppend(load: PendingLoadResult, oldId: number, newIdentifier: string,
  save: (list: PendingReplace[]) => Promise<boolean>): Promise<boolean> {
  if (!load.ok) {
    return false;
  }
  const next = appendPendingList(load.list, oldId, newIdentifier);
  return await save(next);
}
