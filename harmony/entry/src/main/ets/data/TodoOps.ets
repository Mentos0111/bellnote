/**
 * 「改系统日历 + 记本地账本」的可恢复写入层。
 *
 * 为什么需要：日历和 Preferences 是两份存储，不能一个事务一起提交。以前先写日历、再写账本，
 * 账本写失败只 toast 成功（或对账修复只 hilog），下一轮对账就会拿旧账本把刚写好的待办判成
 * 「多 / 已删」，点修复会删数据或重复写。
 *
 * 做法（每个写操作都一样）：
 *   1) 写日历前先把这次操作持久化成 pending（op / oldId / newId / 稳定 identifier / 完整 TodoSpec / ledgerId）；
 *   2) 日历写成功后把 newId / calendarDone 记进 pending；
 *   3) 再写账本，账本写成功后清掉 pending；
 *   4) 启动 / 进对账 / 再次保存前调用 recoverPendingTodoOps：按 eventId / 稳定 identifier 在日历里找回事件，
 *      把账本补完（幂等）。没清掉的 pending 会让对账整轮报错（error='pending'），不会启用「多 / 已删」修复。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  addCalendarTodo, calendarEventExists, deleteAccessibleEvent, deleteCalendarTodo, findOwnTodoById,
  findOwnTodoByIdentifier, settleCalendarPending, updateCalendarTodo, CAL_WRITE_FAILED, CAL_WRITE_UNVERIFIED
} from './CalendarStore';
import {
  ledgerAfterUpdate, ledgerAttachById, LEDGER_WRITE_FAILED, LEDGER_WRITE_OK, ledgerRemoveByEventId, loadLedger,
  recordLedgerNew, SOURCE_BASELINE
} from './TodoLedger';
import { TodoItem } from '../model/TodoModel';
import { sameTitle } from '../model/ReconcileModel';
import { TodoContent } from '../sync/SyncModels';
import {
  syncBlockCodeForAdopt, syncBlockCodeForEvent, syncRoleBlockForAdd, syncRoleBlockForEvent
} from '../sync/SyncGuard';
import { acquireAppWrite } from '../sync/AppWriteLock';
import { requestAutoSync } from '../sync/SyncAuto';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteTodoOp';
const PREFS_NAME = 'bellnote_harmony';
const PENDING_KEY = 'todo_pending_ops';

/** 一条还没收尾的写操作。字段都是基本类型，JSON 落 Preferences 的 todo_pending_ops。 */
export class PendingTodoOp {
  op: string = '';
  oldId: string = '';
  newId: string = '';
  identifier: string = '';
  item: TodoItem = new TodoItem('', '', 0, 5, '', '不重复');
  ledgerId: number = 0;
  source: string = 'manual';
  calendarDone: boolean = false;
  accessible: boolean = false;
  createdAt: number = 0;
}

/** 一次写操作的结果。calendarWritten=true 而 ok=false 表示「日历写了、账本没写上」——必须明确报错。 */
export class TodoOpResult {
  ok: boolean = false;
  calendarWritten: boolean = false;
  unverified: boolean = false;
  eventId: string = '';
  error: string = '';

  constructor(ok: boolean, calendarWritten: boolean, unverified: boolean, eventId: string, error: string) {
    this.ok = ok;
    this.calendarWritten = calendarWritten;
    this.unverified = unverified;
    this.eventId = eventId;
    this.error = error;
  }
}

/** 收尾结果：ok=false 表示 pending 存储读不出来；remaining>0 表示还有没收完的（对账必须整轮报错）。 */
export class PendingRecovery {
  ok: boolean = true;
  recovered: number = 0;
  remaining: number = 0;
}

/** 只读查看 pending 队列的结果：ok=false 表示读/解析失败；count 是待收尾条数。 */
export class PendingTodoOpsStatus {
  ok: boolean = true;
  count: number = 0;
}

let opSeq = 0;

function newIdentifier(prefix: string): string {
  opSeq++;
  return prefix + '-' + Date.now().toString() + '-' + opSeq.toString() + '-' +
    Math.floor(Math.random() * 1000000).toString();
}

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: PREFS_NAME });
}

function isTodoItemLike(v: TodoItem | null): boolean {
  if (v === null || v === undefined || typeof v !== 'object') {
    return false;
  }
  return typeof v.title === 'string' && typeof v.startMillis === 'number' &&
    typeof v.durationMinutes === 'number' && typeof v.note === 'string' && typeof v.repeat === 'string' &&
    typeof v.id === 'string';
}

/** 读 pending。null = 读/解析失败（不是空）；坏一份就整份不用。 */
async function loadPendingOps(ctx: common.UIAbilityContext): Promise<PendingTodoOp[] | null> {
  try {
    const p = await getPrefs(ctx);
    const raw = await p.get(PENDING_KEY, '') as string;
    if (raw === undefined || raw === null || raw.length === 0) {
      return [];
    }
    const parsed = JSON.parse(raw) as PendingTodoOp[];
    if (!Array.isArray(parsed)) {
      return null;
    }
    const out: PendingTodoOp[] = [];
    for (let i = 0; i < parsed.length; i++) {
      const s = parsed[i];
      if (s === null || s === undefined || typeof s !== 'object' || Array.isArray(s)) {
        return null;
      }
      if (typeof s.op !== 'string' || typeof s.oldId !== 'string' || typeof s.newId !== 'string' ||
        typeof s.identifier !== 'string' || typeof s.source !== 'string' ||
        typeof s.calendarDone !== 'boolean' || typeof s.accessible !== 'boolean' ||
        typeof s.ledgerId !== 'number' || typeof s.createdAt !== 'number') {
        return null;
      }
      if (!isTodoItemLike(s.item)) {
        return null;
      }
      out.push(s);
    }
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadPendingOps error=%{public}s', JSON.stringify(e));
    return null;
  }
}

async function savePendingOps(ctx: common.UIAbilityContext, list: PendingTodoOp[]): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(PENDING_KEY, JSON.stringify(list));
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'savePendingOps error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/**
 * 只读查看 todo_pending_ops 条数（**不收尾、不改任何数据**）。
 * 后台对账不能用 recoverPendingTodoOps（那会写日历/账本），改用这个：有 pending 或读不出来 → 调用方 fail-closed。
 */
export async function pendingTodoOpsStatus(ctx: common.UIAbilityContext): Promise<PendingTodoOpsStatus> {
  const st = new PendingTodoOpsStatus();
  const ops = await loadPendingOps(ctx);
  if (ops === null) {
    st.ok = false;
    st.count = -1;
    return st;
  }
  st.ok = true;
  st.count = ops.length;
  return st;
}

function sameOp(a: PendingTodoOp, b: PendingTodoOp): boolean {
  return a.op === b.op && a.oldId === b.oldId && a.identifier === b.identifier && a.createdAt === b.createdAt;
}

async function appendPendingOp(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  const ops = await loadPendingOps(ctx);
  if (ops === null) {
    return false;
  }
  ops.push(op);
  return await savePendingOps(ctx, ops);
}

async function updatePendingOp(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  const ops = await loadPendingOps(ctx);
  if (ops === null) {
    return false;
  }
  for (let i = 0; i < ops.length; i++) {
    if (sameOp(ops[i], op)) {
      ops[i] = op;
      return await savePendingOps(ctx, ops);
    }
  }
  return false;
}

async function removePendingOp(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  const ops = await loadPendingOps(ctx);
  if (ops === null) {
    return false;
  }
  const rest: PendingTodoOp[] = [];
  let removed = false;
  for (let i = 0; i < ops.length; i++) {
    if (sameOp(ops[i], op)) {
      removed = true;
    } else {
      rest.push(ops[i]);
    }
  }
  if (!removed) {
    return true;
  }
  return await savePendingOps(ctx, rest);
}

/** 新建后把 eventId 记进账本：优先按 ledger.id 回填（对账补齐），没有就 recordLedgerNew（App 新建 / 迁移）。 */
async function ledgerWriteForAttach(ctx: common.UIAbilityContext, op: PendingTodoOp,
  eventId: string): Promise<boolean> {
  if (op.ledgerId > 0) {
    const r = await ledgerAttachById(ctx, op.ledgerId, op.item, eventId, op.source);
    if (r === LEDGER_WRITE_OK) {
      return true;
    }
    if (r === LEDGER_WRITE_FAILED) {
      return false;
    }
    // NOT_FOUND：账本里那一行没了 → 落到按 eventId / 同标题+时间记一笔（不丢日历事件）
  }
  return await recordLedgerNew(ctx, op.item, eventId, op.source);
}

/** 更新后改账本：优先按 ledger.id；否则按 old eventId 找行；找不到不能默默成功 → 按新 eventId 记一行。 */
async function ledgerWriteForUpdate(ctx: common.UIAbilityContext, op: PendingTodoOp, oldEventId: string,
  newEventId: string): Promise<boolean> {
  if (op.ledgerId > 0) {
    const r = await ledgerAttachById(ctx, op.ledgerId, op.item, newEventId, op.source);
    if (r === LEDGER_WRITE_OK) {
      return true;
    }
    if (r === LEDGER_WRITE_FAILED) {
      return false;
    }
  }
  const r2 = await ledgerAfterUpdate(ctx, oldEventId, op.item, newEventId);
  if (r2 === LEDGER_WRITE_OK) {
    return true;
  }
  if (r2 === LEDGER_WRITE_FAILED) {
    return false;
  }
  // NOT_FOUND：旧 id 在账本里找不到 → 改成按新 id 记一行（幂等），并在日志里明说
  hilog.info(LOG_DOMAIN, LOG_TAG, 'ledger row missing for old event; record new instead');
  return await recordLedgerNew(ctx, op.item, newEventId, op.source);
}

function sameTodoContent(cal: TodoItem, item: TodoItem): boolean {
  return cal.title === item.title && cal.startMillis === item.startMillis &&
    cal.durationMinutes === item.durationMinutes && cal.note === item.note && cal.repeat === item.repeat;
}

async function settleAdd(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  let eventId = '';
  if (op.newId.length > 0 && op.newId !== '0') {
    const byId = await findOwnTodoById(ctx, op.newId);
    if (!byId.ok) {
      return false;
    }
    if (byId.found && byId.todo !== null) {
      eventId = byId.todo.id;
    }
  }
  if (eventId.length === 0 && op.identifier.length > 0) {
    const byIdent = await findOwnTodoByIdentifier(ctx, op.identifier);
    if (!byIdent.ok) {
      return false;
    }
    if (byIdent.found && byIdent.todo !== null) {
      eventId = byIdent.todo.id;
    }
  }
  if (eventId.length === 0) {
    // 日历里确实没有这次新建（或之后被用户删了）：没有要补记的账，撤掉 pending
    hilog.info(LOG_DOMAIN, LOG_TAG, 'settle add: event not found, drop pending');
    return true;
  }
  return await ledgerWriteForAttach(ctx, op, eventId);
}

async function settleUpdate(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  if (op.newId.length > 0 && op.newId !== '0' && op.newId !== op.oldId) {
    const byNew = await findOwnTodoById(ctx, op.newId);
    if (!byNew.ok) {
      return false;
    }
    if (byNew.found) {
      return await ledgerWriteForUpdate(ctx, op, op.oldId, op.newId);
    }
  }
  if (op.identifier.length > 0) {
    const byIdent = await findOwnTodoByIdentifier(ctx, op.identifier);
    if (!byIdent.ok) {
      return false;
    }
    if (byIdent.found && byIdent.todo !== null) {
      return await ledgerWriteForUpdate(ctx, op, op.oldId, byIdent.todo.id);
    }
  }
  const byOld = await findOwnTodoById(ctx, op.oldId);
  if (!byOld.ok) {
    return false;
  }
  if (byOld.found && byOld.todo !== null) {
    if (op.calendarDone || sameTodoContent(byOld.todo, op.item)) {
      return await ledgerWriteForUpdate(ctx, op, op.oldId, byOld.todo.id);
    }
  }
  // 既没有新事件、旧事件也没被改过：写入没落地，撤掉 pending
  hilog.info(LOG_DOMAIN, LOG_TAG, 'settle update: no trace of write, drop pending');
  return true;
}

async function settleDelete(ctx: common.UIAbilityContext, op: PendingTodoOp): Promise<boolean> {
  if (!op.calendarDone) {
    const ex = await calendarEventExists(ctx, op.oldId, op.accessible);
    if (!ex.ok) {
      return false;
    }
    if (ex.exists) {
      // 日历删除没落地：撤销这次 pending，事件原样保留
      return true;
    }
  }
  return await ledgerRemoveByEventId(ctx, op.oldId);
}

/**
 * 收尾所有 pending（幂等）。启动、进对账、再次保存/删除前调用。
 * 只要还有 remaining>0 或 ok=false，调用方就不能拿「比对了的旧账本」去启用修复。
 */
export async function recoverPendingTodoOpsCore(ctx: common.UIAbilityContext): Promise<PendingRecovery> {
  const res = new PendingRecovery();
  await settleCalendarPending(ctx);
  const ops = await loadPendingOps(ctx);
  if (ops === null) {
    res.ok = false;
    res.remaining = -1;
    return res;
  }
  if (ops.length === 0) {
    return res;
  }
  const rest: PendingTodoOp[] = [];
  for (let i = 0; i < ops.length; i++) {
    const op = ops[i];
    let settled = false;
    try {
      if (op.op === 'add') {
        settled = await settleAdd(ctx, op);
      } else if (op.op === 'update') {
        settled = await settleUpdate(ctx, op);
      } else if (op.op === 'delete') {
        settled = await settleDelete(ctx, op);
      } else {
        settled = true;
      }
    } catch (e) {
      settled = false;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'settle error=%{public}s', JSON.stringify(e));
    }
    if (settled) {
      res.recovered++;
    } else {
      rest.push(op);
    }
  }
  if (rest.length !== ops.length) {
    if (!(await savePendingOps(ctx, rest))) {
      res.ok = false;
    }
  }
  res.remaining = rest.length;
  if (res.recovered > 0 || res.remaining > 0) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'recover pending recovered=%{public}d remaining=%{public}d',
      res.recovered, res.remaining);
  }
  return res;
}

/**
 * 新建：先 pending → 写日历（带稳定 identifier，重试按它认领不会重复建）→ 记账本 → 清 pending。
 * identifier 传 '' 时生成新的（普通新建）；旧 Preferences 迁移传固定 identifier。
 */
export async function addTodoWithLedgerCore(ctx: common.UIAbilityContext, item: TodoItem, identifier: string,
  source: string, ledgerId: number): Promise<TodoOpResult> {
  const op = new PendingTodoOp();
  op.op = 'add';
  op.identifier = identifier.length > 0 ? identifier : newIdentifier('bellnote-add');
  op.item = item;
  op.source = source.length > 0 ? source : 'manual';
  op.ledgerId = ledgerId;
  op.createdAt = Date.now();
  if (!(await appendPendingOp(ctx, op))) {
    return new TodoOpResult(false, false, false, '', 'pending');
  }
  const rawId = await addCalendarTodo(ctx, item, op.identifier);
  let eventId = rawId;
  if (eventId.length === 0 || eventId === '0') {
    // 不能断定「没写进去」：按 identifier 读一遍日历确认
    const check = await findOwnTodoByIdentifier(ctx, op.identifier);
    if (!check.ok) {
      return new TodoOpResult(false, false, false, '', 'calendar');
    }
    if (check.found && check.todo !== null) {
      eventId = check.todo.id;
    } else {
      await removePendingOp(ctx, op);
      return new TodoOpResult(false, false, false, '', 'calendar');
    }
  }
  op.newId = eventId;
  op.calendarDone = true;
  await updatePendingOp(ctx, op);
  const ledgerOk = await ledgerWriteForAttach(ctx, op, eventId);
  if (!ledgerOk) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'add: calendar written but ledger save failed');
    return new TodoOpResult(false, true, false, eventId, 'ledger');
  }
  await removePendingOp(ctx, op);
  return new TodoOpResult(true, true, false, eventId, '');
}

/** 编辑：先 pending → updateCalendarTodo（可能重建新事件，带同一 identifier）→ 改账本 → 清 pending。 */
export async function updateTodoWithLedgerCore(ctx: common.UIAbilityContext, oldEventId: string, item: TodoItem,
  identifier: string, source: string, ledgerId: number): Promise<TodoOpResult> {
  if (oldEventId.length === 0 || oldEventId === '0') {
    return new TodoOpResult(false, false, false, '', 'calendar');
  }
  // 同步冲突未决（或同步状态读不出来）的待办不允许本地改写（对齐 Android LocalWritePolicy；读不出时保守拒绝）
  const blockUpd = await syncBlockCodeForEvent(ctx, oldEventId);
  if (blockUpd.length > 0) {
    return new TodoOpResult(false, false, false, '', blockUpd);
  }
  const op = new PendingTodoOp();
  op.op = 'update';
  op.oldId = oldEventId;
  op.identifier = identifier.length > 0 ? identifier : newIdentifier('bellnote-upd-' + oldEventId);
  op.item = item;
  op.source = source.length > 0 ? source : 'manual';
  op.ledgerId = ledgerId;
  op.createdAt = Date.now();
  if (!(await appendPendingOp(ctx, op))) {
    return new TodoOpResult(false, false, false, '', 'pending');
  }
  const wr = await updateCalendarTodo(ctx, oldEventId, item, op.identifier);
  if (wr.status === CAL_WRITE_FAILED) {
    // updateEvent 抛错 = 没写进去 → 撤掉 pending（不留一个永远收不了尾的坑）
    await removePendingOp(ctx, op);
    return new TodoOpResult(false, false, false, '', 'calendar');
  }
  const unverified = wr.status === CAL_WRITE_UNVERIFIED;
  op.newId = wr.eventId;
  op.calendarDone = true;
  await updatePendingOp(ctx, op);
  const ledgerOk = await ledgerWriteForUpdate(ctx, op, oldEventId, wr.eventId);
  if (!ledgerOk) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'update: calendar written but ledger save failed');
    return new TodoOpResult(false, true, unverified, wr.eventId, 'ledger');
  }
  await removePendingOp(ctx, op);
  return new TodoOpResult(true, true, unverified, wr.eventId, '');
}

/** 删除：先 pending → 删日历 → 标 calendarDone → 去账本 → 清 pending。 */
export async function deleteTodoWithLedgerCore(ctx: common.UIAbilityContext, eventId: string,
  accessible: boolean): Promise<TodoOpResult> {
  if (eventId.length === 0 || eventId === '0') {
    return new TodoOpResult(true, false, false, eventId, '');
  }
  const blockDel = await syncBlockCodeForEvent(ctx, eventId);
  if (blockDel.length > 0) {
    return new TodoOpResult(false, false, false, eventId, blockDel);
  }
  const op = new PendingTodoOp();
  op.op = 'delete';
  op.oldId = eventId;
  op.source = 'manual';
  op.accessible = accessible;
  op.createdAt = Date.now();
  if (!(await appendPendingOp(ctx, op))) {
    return new TodoOpResult(false, false, false, eventId, 'pending');
  }
  const delOk = accessible ? await deleteAccessibleEvent(ctx, eventId) : await deleteCalendarTodo(ctx, eventId);
  if (!delOk) {
    // 删除抛错不一定真没删：按 id 查一下（accessible 时查所有可访问日历，非本应用事件也认得）
    const ex = await calendarEventExists(ctx, eventId, accessible);
    if (!ex.ok) {
      return new TodoOpResult(false, false, false, eventId, 'calendar');
    }
    if (ex.exists) {
      await removePendingOp(ctx, op);
      return new TodoOpResult(false, false, false, eventId, 'calendar');
    }
  }
  op.calendarDone = true;
  await updatePendingOp(ctx, op);
  const ledgerOk = await ledgerRemoveByEventId(ctx, eventId);
  if (!ledgerOk) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'delete: calendar deleted but ledger save failed');
    return new TodoOpResult(false, true, false, eventId, 'ledger');
  }
  await removePendingOp(ctx, op);
  return new TodoOpResult(true, true, false, eventId, '');
}

/**
 * 「全部日程」→「纳入 Bellnote 管理」（对齐 Android AllEventsActivity.adopt →
 * TodoStore.record(info.toSpec(), info.id, SOURCE_BASELINE)）：
 * 只把事件字段记进本地账本（source='baseline'），**不改日历原件**、不写 pending。
 * 先持 SYNC_GATE 串行，并按 SyncGuard 的同一套规则预检：待分配 / 无权限 / 冲突未决 /
 * 同步状态读不出 / 内容不符合同步限制 一律拒绝、不写账本；返回 error 为拒绝码。
 */
async function adoptEventCore(ctx: common.UIAbilityContext, item: TodoItem): Promise<TodoOpResult> {
  const roleCode = await syncRoleBlockForAdd(ctx);
  if (roleCode.length > 0) {
    return new TodoOpResult(false, false, false, item.id, roleCode);
  }
  const roleEventCode = await syncRoleBlockForEvent(ctx, item.id);
  if (roleEventCode.length > 0) {
    return new TodoOpResult(false, false, false, item.id, roleEventCode);
  }
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    return new TodoOpResult(false, false, false, item.id, 'ledger');
  }
  // 与 recordLedgerNew 完全同一口径找「这次会被更新的那一行」：先按 eventId，再按「无 eventId + 同标题 + 同开始时间」
  let targetId = -1;
  for (let i = 0; i < ledger.length; i++) {
    if (ledger[i].eventId === item.id) {
      targetId = ledger[i].id;
      break;
    }
  }
  if (targetId < 0) {
    for (let i = 0; i < ledger.length; i++) {
      if (ledger[i].eventId.length === 0 && sameTitle(ledger[i].title, item.title) &&
        ledger[i].startMillis === item.startMillis) {
        targetId = ledger[i].id;
        break;
      }
    }
  }
  const content = TodoContent.forLedger(item.title, Math.floor(item.startMillis),
    Math.floor(item.durationMinutes), item.note.length === 0 ? null : item.note, 'NONE', true, item.allDay);
  const guardCode = await syncBlockCodeForAdopt(ctx, targetId, content);
  if (guardCode.length > 0) {
    return new TodoOpResult(false, false, false, item.id, guardCode);
  }
  const ok = await recordLedgerNew(ctx, item, item.id, SOURCE_BASELINE);
  if (!ok) {
    return new TodoOpResult(false, false, false, item.id, 'ledger');
  }
  return new TodoOpResult(true, false, false, item.id, '');
}

// ---------------- 公开写入口：持 SYNC_GATE + 跨进程 app_write.lock（B2 返工；内部 *Core 不取锁，持锁的 SyncEngine/ReconcileEngine 调 Core） ----------------
// 拿不到跨进程锁（短暂重试后仍被占）→ 如实返回失败（ok=false / error='busy'），绝不绕过锁去写。
// 成功写完（或回收完 pending）后 requestAutoSync()：防抖/单飞由 SyncAuto 负责；自动同步自己的落账走 *Core，不会回声。

export async function recoverPendingTodoOps(ctx: common.UIAbilityContext): Promise<PendingRecovery> {
  let release: () => void;
  try {
    release = await acquireAppWrite(ctx);
  } catch (e) {
    const busy = new PendingRecovery();
    busy.ok = false;
    busy.remaining = -1;
    return busy;
  }
  let r: PendingRecovery;
  try {
    r = await recoverPendingTodoOpsCore(ctx);
  } finally {
    release();
  }
  if (r.ok && r.recovered > 0) {
    requestAutoSync();
  }
  return r;
}

export async function addTodoWithLedger(ctx: common.UIAbilityContext, item: TodoItem, identifier: string,
  source: string, ledgerId: number): Promise<TodoOpResult> {
  let release: () => void;
  try {
    release = await acquireAppWrite(ctx);
  } catch (e) {
    return new TodoOpResult(false, false, false, '', 'busy');
  }
  let r: TodoOpResult;
  try {
    // 本地入口角色门禁：待分配不能新建；SyncEngine 内部落账走 *Core 不受此限。
    const roleCode = await syncRoleBlockForAdd(ctx);
    r = roleCode.length > 0 ? new TodoOpResult(false, false, false, '', roleCode) :
      await addTodoWithLedgerCore(ctx, item, identifier, source, ledgerId);
  } finally {
    release();
  }
  if (r.ok) {
    requestAutoSync();
  }
  return r;
}

export async function updateTodoWithLedger(ctx: common.UIAbilityContext, oldEventId: string, item: TodoItem,
  identifier: string, source: string, ledgerId: number): Promise<TodoOpResult> {
  let release: () => void;
  try {
    release = await acquireAppWrite(ctx);
  } catch (e) {
    return new TodoOpResult(false, false, false, oldEventId, 'busy');
  }
  let r: TodoOpResult;
  try {
    const roleCode = await syncRoleBlockForEvent(ctx, oldEventId);
    r = roleCode.length > 0 ? new TodoOpResult(false, false, false, '', roleCode) :
      await updateTodoWithLedgerCore(ctx, oldEventId, item, identifier, source, ledgerId);
  } finally {
    release();
  }
  if (r.ok) {
    requestAutoSync();
  }
  return r;
}

export async function deleteTodoWithLedger(ctx: common.UIAbilityContext, eventId: string,
  accessible: boolean): Promise<TodoOpResult> {
  let release: () => void;
  try {
    release = await acquireAppWrite(ctx);
  } catch (e) {
    return new TodoOpResult(false, false, false, eventId, 'busy');
  }
  let r: TodoOpResult;
  try {
    const roleCode = await syncRoleBlockForEvent(ctx, eventId);
    r = roleCode.length > 0 ? new TodoOpResult(false, false, false, eventId, roleCode) :
      await deleteTodoWithLedgerCore(ctx, eventId, accessible);
  } finally {
    release();
  }
  if (r.ok) {
    requestAutoSync();
  }
  return r;
}

/**
 * 纳入管理（账本写入）：持 SYNC_GATE + 跨进程 app_write.lock 的公开入口。成功只记账本、不改日历；
 * 读失败 / 冲突 / 同步状态读不出 / 角色限制时 ok=false，error=拒绝码，界面据此提示。
 */
export async function adoptEventWithLedger(ctx: common.UIAbilityContext, item: TodoItem): Promise<TodoOpResult> {
  if (item.id.length === 0 || item.id === '0') {
    return new TodoOpResult(false, false, false, item.id, 'calendar');
  }
  let release: () => void;
  try {
    release = await acquireAppWrite(ctx);
  } catch (e) {
    return new TodoOpResult(false, false, false, item.id, 'busy');
  }
  let r: TodoOpResult;
  try {
    r = await adoptEventCore(ctx, item);
  } finally {
    release();
  }
  if (r.ok) {
    requestAutoSync();
  }
  return r;
}
