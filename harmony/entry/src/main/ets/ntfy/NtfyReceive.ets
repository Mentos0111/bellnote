/**
 * ntfy 收件最小切片（Round 31，含独立审查返工）：用户填一个 ntfy 主题（+可选服务器），「立即补查」去拉
 * `<server>/<topic>/json?poll=1&since=<秒>`（NDJSON），解析 event=message 的正文：
 *   - 只认 JSON 推送（Android TodoParser 的 JSON 格式最小子集）：{"title":"…","time":"yyyy-MM-dd HH:mm",
 *     "duration":60, "note":"…"}；title 缺省用 ntfy 消息自带的 title 兜底；
 *   - time 只要求能被解析（yyyy-MM-dd HH:mm 本地时间），**不比较 now**：过去时间照常写入（会进首页「已过期」组，与 Android 一致）；
 *   - duration：默认 15 分钟；数字或数字字符串 → Math.floor 后 coerce 到 5..1440；非法回退 15；
 *   - 「严格识别」（默认开）：认不出标题/时间的丢弃；关掉时「有标题但没时间」按当前时间+1 小时写（Android 非严格口径）；
 *   - 写前按「同标题（trim）+ 同开始时间」找本应用已有待办：同内容跳过（不重复建）；内容不同走 updateTodoWithLedger 更新；
 *     没有则 addTodoWithLedger（写系统日历+账本，与手动新建同一套 pending 恢复）；
 *   - 模块级单飞（ntfyRunning）；游标按主题分开存；只有整批都成功收尾才推进游标（有失败/中途异常不推进，下次重拉，
 *     重复消息由上面的去重兜底）；autoImport 关闭只拉不写、也不推进游标；
 *   - action=delete/move 这类命令与自然语言纯文本解析、消息记录 200 条、后台定时轮询、通知监听——本轮未实现；
 *   - 失败不写成功：HTTP 错/网络错/服务器地址不对/响应不是文本 → ok=false + 失败摘要（写 prefs 给页面显示）。
 * 偏好放独立文件 bellnote_ntfy（不碰同步/账本偏好）；主题只进请求 URL，不写日志。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { checkEndpoint } from '../sync/SyncModels';
import { TodoItem } from '../model/TodoModel';
import { ntfyContentSame, ntfyUpdateRepeat } from '../model/NtfyMergeModel';
import { loadCalendarTodos } from '../data/CalendarStore';
import { addTodoWithLedger, recoverPendingTodoOps, updateTodoWithLedger } from '../data/TodoOps';

const PREFS = 'bellnote_ntfy';
export const DEFAULT_WINDOW_SECONDS = 2 * 60 * 60;
const MAX_MESSAGES = 30;
const DEFAULT_DURATION_MINUTES = 15;
const MIN_DURATION_MINUTES = 5;
const MAX_DURATION_MINUTES = 1440;
const MAX_TITLE_CHARS = 200;
const MAX_NOTE_CHARS = 4096;

/** 模块级单飞：同步/旋转/重进页面都不会并发跑两份补查。 */
let ntfyRunning: boolean = false;

export class NtfyKeys {
  static readonly enabled: string = 'ntfy_enabled';
  static readonly server: string = 'ntfy_server';
  static readonly topic: string = 'ntfy_topic';
  static readonly autoImport: string = 'ntfy_auto_import';
  static readonly strictParse: string = 'ntfy_strict_parse';
  static readonly lastSummary: string = 'ntfy_last_summary';
  static readonly lastAt: string = 'ntfy_last_at';
}

/** 每主题各自的游标键（换主题不沿用旧游标）。 */
function sinceKey(topic: string): string {
  return 'ntfy_since_' + topic;
}

export class NtfyConfig {
  enabled: boolean = false;
  server: string = 'https://ntfy.sh';
  topic: string = '';
  autoImport: boolean = true;
  strictParse: boolean = true;
}

export class NtfyCatchUpResult {
  ok: boolean = true;
  skipped: boolean = false;
  fetched: number = 0;
  wrote: number = 0;
  dropped: number = 0;
  summary: string = '';
}

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: PREFS });
}

/**
 * WorkScheduler 的扩展进程和 UI 进程各有一份 preferences 内存缓存：后台到点写完 last_summary/游标后，
 * UI 进程的旧缓存里还是旧值（再 flush 还会把旧值写回去）。页面打开/补查前先把这个文件的缓存丢掉，
 * 下次 getPreferences 会重新从磁盘读（已实测：不刷新会看到旧「上次补查」）。
 */
export async function refreshNtfyPrefs(ctx: common.UIAbilityContext): Promise<void> {
  try {
    await preferences.removePreferencesFromCache(ctx, { name: PREFS });
  } catch (e) {
    // ignore
  }
  // 后台 catchUpNtfy（workScheduler 独立进程）写的是 bellnote_harmony 的 todo_ledger / todo_pending_ops：
  // UI 进程的同一份 preferences 缓存里还是旧账本 → 会漏后台新增待办、对账假「多」、UI 再写账本会把后台那行盖掉。
  try {
    await preferences.removePreferencesFromCache(ctx, { name: 'bellnote_harmony' });
  } catch (e2) {
    // ignore
  }
}

export async function loadNtfyConfig(ctx: common.UIAbilityContext): Promise<NtfyConfig> {
  const c = new NtfyConfig();
  try {
    const p = await getPrefs(ctx);
    c.enabled = (await p.get(NtfyKeys.enabled, false)) === true;
    const srv = await p.get(NtfyKeys.server, 'https://ntfy.sh');
    c.server = typeof srv === 'string' && srv.length > 0 ? srv as string : 'https://ntfy.sh';
    const tp = await p.get(NtfyKeys.topic, '');
    c.topic = typeof tp === 'string' ? tp as string : '';
    c.autoImport = (await p.get(NtfyKeys.autoImport, true)) === true;
    c.strictParse = (await p.get(NtfyKeys.strictParse, true)) === true;
  } catch (e) {
    // 读偏好失败：保持默认（关闭）
  }
  return c;
}

export async function saveNtfyConfig(ctx: common.UIAbilityContext, c: NtfyConfig): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(NtfyKeys.enabled, c.enabled);
    await p.put(NtfyKeys.server, c.server);
    await p.put(NtfyKeys.topic, c.topic);
    await p.put(NtfyKeys.autoImport, c.autoImport);
    await p.put(NtfyKeys.strictParse, c.strictParse);
    await p.flush();
    return true;
  } catch (e) {
    return false;
  }
}

/** 设置页「输入渠道」里的 tvNtfySummary：没启用返回 ''（原版 GONE 不占地方）。 */
export async function ntfySettingsSummary(ctx: common.UIAbilityContext): Promise<string> {
  const c = await loadNtfyConfig(ctx);
  if (!c.enabled) {
    return '';
  }
  return c.topic.trim().length > 0 ? '已开启：电脑上的待办会同步进日历' : '已开启，还没填主题';
}

/** 第三方通道页「ntfy 模式」行摘要（对齐 ThirdPartyActivity.renderNtfySummary）。 */
export async function ntfyRowSummary(ctx: common.UIAbilityContext): Promise<string> {
  const c = await loadNtfyConfig(ctx);
  if (!c.enabled) {
    return '未开启';
  }
  if (c.topic.trim().length === 0) {
    return '已开启，还没填主题';
  }
  return '已开启 · ' + c.topic;
}

async function readLastSummary(ctx: common.UIAbilityContext): Promise<string> {
  try {
    const p = await getPrefs(ctx);
    const v = await p.get(NtfyKeys.lastSummary, '');
    return typeof v === 'string' ? v as string : '';
  } catch (e) {
    return '';
  }
}

export async function ntfyLastSummary(ctx: common.UIAbilityContext): Promise<string> {
  return await readLastSummary(ctx);
}

/** 解析 Android 推送的 "yyyy-MM-dd HH:mm"（本地时间）→ 毫秒；不合法返回 0。 */
export function parsePushTime(raw: string): number {
  const m = raw.trim().match(/^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})$/);
  if (m === null) {
    return 0;
  }
  const y = parseInt(m[1], 10);
  const mo = parseInt(m[2], 10);
  const d = parseInt(m[3], 10);
  const hh = parseInt(m[4], 10);
  const mi = parseInt(m[5], 10);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) {
    return 0;
  }
  const dt = new Date(y, mo - 1, d, hh, mi, 0, 0);
  if (dt.getFullYear() !== y || dt.getMonth() !== mo - 1 || dt.getDate() !== d) {
    return 0;
  }
  return dt.getTime();
}

interface NtfyPushJson {
  title?: string;
  time?: string;
  duration?: number | string;
  note?: string;
  action?: string;
}

class NtfyNdjsonLine {
  event?: string;
  id?: string;
  time?: number;
  title?: string;
  message?: string;
}

class NtfyMsg {
  id: string = '';
  timeSeconds: number = 0;
  title: string = '';
  text: string = '';
}

function parseNdjsonMessages(raw: string): NtfyMsg[] {
  const out: NtfyMsg[] = [];
  const lines = raw.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (t.length === 0 || t.charAt(0) !== '{') {
      continue;
    }
    let v: NtfyNdjsonLine;
    try {
      v = JSON.parse(t) as NtfyNdjsonLine;
    } catch (e) {
      continue;
    }
    const event = typeof v.event === 'string' ? v.event.trim().toLowerCase() : '';
    if (event.length > 0 && event !== 'message') {
      continue;
    }
    const text = typeof v.message === 'string' ? v.message : '';
    if (text.trim().length === 0) {
      continue;
    }
    const m = new NtfyMsg();
    m.id = typeof v.id === 'string' ? v.id : '';
    m.timeSeconds = typeof v.time === 'number' ? v.time : 0;
    m.title = typeof v.title === 'string' ? v.title : '';
    m.text = text;
    out.push(m);
  }
  return out;
}

class ParsedPush {
  ok: boolean = false;
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = DEFAULT_DURATION_MINUTES;
  note: string = '';
}

/** 只认 JSON 推送（最小子集）。认不出标题/时间 → ok=false（丢弃，不写）。过去时间照常可写（不当丢弃理由）。 */
export function parsePushText(text: string, now: number, strict: boolean, fallbackTitle: string): ParsedPush {
  const p: ParsedPush = new ParsedPush();
  let j: NtfyPushJson;
  try {
    j = JSON.parse(text.trim()) as NtfyPushJson;
  } catch (e) {
    return p;
  }
  if (j === null || j === undefined) {
    return p;
  }
  if (typeof j.action === 'string' && j.action.trim().length > 0 &&
    j.action.trim().toLowerCase() !== 'add' && j.action.trim().toLowerCase() !== 'create') {
    // 删除/移动等命令本轮不做（最小切片），按「没写」计
    return p;
  }
  let title = typeof j.title === 'string' ? j.title.trim() : '';
  if (title.length === 0) {
    // ntfy 消息自带的 title 兜底（Android TodoParser.parseAll(title, text, now) 的 title 参数）
    title = fallbackTitle.trim();
  }
  if (title.length === 0) {
    return p;
  }
  if (title.length > MAX_TITLE_CHARS) {
    title = title.substring(0, MAX_TITLE_CHARS).trim();
  }
  let start = typeof j.time === 'string' ? parsePushTime(j.time) : 0;
  if (start <= 0) {
    if (strict) {
      return p;
    }
    start = now + 60 * 60 * 1000;
  }
  // 注意：这里不比较 start 与 now —— Android 对完整日期时间不做「必须未来」判断，过去时间照常写入（进首页「已过期」组）。
  let dur = DEFAULT_DURATION_MINUTES;
  let durValid = false;
  if (typeof j.duration === 'number') {
    if (Number.isFinite(j.duration)) {
      durValid = true;
      dur = Math.floor(j.duration);
    }
  } else if (typeof j.duration === 'string' && j.duration.trim().length > 0) {
    const n = Number(j.duration.trim());
    if (Number.isFinite(n)) {
      durValid = true;
      dur = Math.floor(n);
    }
  }
  if (durValid) {
    if (dur < MIN_DURATION_MINUTES) {
      dur = MIN_DURATION_MINUTES;
    }
    if (dur > MAX_DURATION_MINUTES) {
      dur = MAX_DURATION_MINUTES;
    }
  } else {
    dur = DEFAULT_DURATION_MINUTES;
  }
  let note = typeof j.note === 'string' ? j.note.trim() : '';
  if (note.length > MAX_NOTE_CHARS) {
    note = note.substring(0, MAX_NOTE_CHARS);
  }
  p.ok = true;
  p.title = title;
  p.startMillis = start;
  p.durationMinutes = dur;
  p.note = note;
  return p;
}

/** ntfy 主题名：非空、≤64、只允许 [A-Za-z0-9_-]（拼进 URL 前再 encode）。 */
export function isValidNtfyTopic(topic: string): boolean {
  if (topic.length === 0 || topic.length > 64) {
    return false;
  }
  return /^[A-Za-z0-9_-]+$/.test(topic);
}

export async function catchUpNtfy(ctx: common.UIAbilityContext): Promise<NtfyCatchUpResult> {
  if (ntfyRunning) {
    const r0 = new NtfyCatchUpResult();
    r0.skipped = true;
    r0.summary = '已经在补查了，稍等看结果';
    return r0;
  }
  ntfyRunning = true;
  let lockFile: fs.File | null = null;
  try {
    // 先清本进程的 preferences 缓存（bellnote_ntfy + bellnote_harmony）：不清会读旧账本（漏后台新增/对账假多），
    // 写回时还会把后台写的游标/last_summary/账本盖回旧值。
    await refreshNtfyPrefs(ctx);
    // 跨进程互斥：UI 进程和 workScheduler 进程各有各的 ntfyRunning（模块变量不跨进程），两个同时 catchUp 会读同游标/
    // 同日历快照 → 重复建待办/交叉 flush。用 fileIo 的 fcntl 文件锁（tryLock 非阻塞独占）；拿不到就 skipped。
    // 锁由内核持有，持锁进程崩溃/被杀/结束会自动释放（无需手写超时）；正常结束在 finally unlock+close。
    try {
      lockFile = fs.openSync(ctx.filesDir + '/ntfy_catchup.lock', fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      lockFile.tryLock(true);
    } catch (eLock) {
      if (lockFile !== null) {
        try {
          fs.closeSync(lockFile);
        } catch (eC) {
        }
        lockFile = null;
      }
      const r1 = new NtfyCatchUpResult();
      r1.skipped = true;
      r1.summary = '已经在补查了，稍等看结果';
      return r1;
    }
    return await catchUpNtfyInner(ctx);
  } finally {
    if (lockFile !== null) {
      try {
        lockFile.unlock();
      } catch (eU) {
      }
      try {
        fs.closeSync(lockFile);
      } catch (eD) {
      }
    }
    ntfyRunning = false;
  }
}

async function catchUpNtfyInner(ctx: common.UIAbilityContext): Promise<NtfyCatchUpResult> {
  const res = new NtfyCatchUpResult();
  const cfg = await loadNtfyConfig(ctx);
  if (!cfg.enabled) {
    res.skipped = true;
    res.summary = 'ntfy 模式已关闭，跳过补查';
    return res;
  }
  const topic = cfg.topic.trim();
  if (topic.length === 0) {
    res.skipped = true;
    res.summary = '还没填 ntfy 主题，跳过补查';
    return res;
  }
  if (!isValidNtfyTopic(topic)) {
    res.ok = false;
    res.summary = '补查失败：ntfy 主题只能用字母/数字/-/_（最多 64 个字符）';
    await writeSummary(ctx, res.summary);
    return res;
  }
  const ep = checkEndpoint(cfg.server);
  if (!ep.ok) {
    res.ok = false;
    res.summary = '补查失败：' + (ep.reason.length > 0 ? ep.reason : '服务器地址不对');
    await writeSummary(ctx, res.summary);
    return res;
  }
  // 先收尾上一轮 pending；收不完不拉（避免把写了一半的旧操作叠上来）
  try {
    const rec = await recoverPendingTodoOps(ctx);
    if (!rec.ok || rec.remaining > 0) {
      res.ok = false;
      res.summary = '补查失败：上次修改还没收尾，稍后再试';
      await writeSummary(ctx, res.summary);
      return res;
    }
  } catch (e) {
    res.ok = false;
    res.summary = '补查失败：上次修改还没收尾，稍后再试';
    await writeSummary(ctx, res.summary);
    return res;
  }
  const p = await getPrefs(ctx);
  const nowSec = Math.floor(Date.now() / 1000);
  const floor = nowSec - DEFAULT_WINDOW_SECONDS;
  const sKey = sinceKey(topic);
  const storedRaw = await p.get(sKey, 0);
  const stored = typeof storedRaw === 'number' ? Math.floor(storedRaw as number) : 0;
  const since = (stored >= floor && stored <= nowSec) ? stored : floor;
  const base = ep.normalized.endsWith('/') ? ep.normalized.substring(0, ep.normalized.length - 1) : ep.normalized;
  const url = base + '/' + encodeURIComponent(topic) + '/json?poll=1&since=' + since.toString();

  let raw = '';
  let req: http.HttpRequest | null = null;
  try {
    req = http.createHttp();
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      connectTimeout: 10000,
      readTimeout: 10000,
      header: { 'Accept': 'application/x-ndjson' }
    });
    if (resp.responseCode !== 200) {
      res.ok = false;
      res.summary = '补查失败：ntfy 返回 HTTP ' + resp.responseCode.toString();
      await writeSummary(ctx, res.summary);
      return res;
    }
    if (typeof resp.result !== 'string') {
      res.ok = false;
      res.summary = '补查失败：ntfy 返回的不是文本';
      await writeSummary(ctx, res.summary);
      return res;
    }
    raw = resp.result as string;
  } catch (e) {
    res.ok = false;
    res.summary = '补查失败：网络不通或服务器没响应';
    await writeSummary(ctx, res.summary);
    return res;
  } finally {
    if (req !== null) {
      try {
        await req.destroy();
      } catch (e2) {
      }
    }
  }

  const msgs = parseNdjsonMessages(raw);
  const fresh: NtfyMsg[] = [];
  for (let i = 0; i < msgs.length; i++) {
    if (stored <= 0 || msgs[i].timeSeconds > stored) {
      fresh.push(msgs[i]);
    }
  }
  const take = fresh.length > MAX_MESSAGES ? fresh.slice(fresh.length - MAX_MESSAGES) : fresh;
  res.fetched = take.length;
  if (!cfg.autoImport) {
    // 只拉不写：也不推进游标（重开 autoImport 后还能补写）
    res.summary = '补查：拉到 ' + res.fetched.toString() + ' 条（自动把推送写进日历已关闭，没有写）';
    return res;
  }

  // 去重要对照本应用现有待办：先读日历（读失败就不写、不推进游标）
  let existingList: TodoItem[] = [];
  try {
    const cal = await loadCalendarTodos(ctx);
    if (!cal.ok) {
      res.ok = false;
      res.summary = '补查失败：读本机日历失败，这次没写（下次再试）';
      await writeSummary(ctx, res.summary);
      return res;
    }
    existingList = cal.items;
  } catch (e3) {
    res.ok = false;
    res.summary = '补查失败：读本机日历失败，这次没写（下次再试）';
    await writeSummary(ctx, res.summary);
    return res;
  }

  const now = Date.now();
  let newest = stored;
  let failed = false;
  for (let i = 0; i < take.length; i++) {
    const msg = take[i];
    const parsed = parsePushText(msg.text, now, cfg.strictParse, msg.title);
    if (!parsed.ok) {
      res.dropped++;
      if (msg.timeSeconds > newest) {
        newest = msg.timeSeconds;
      }
      continue;
    }
    // 同标题（trim）+ 同开始时间 → 同一条：同内容跳过，内容不同走更新
    let existing: TodoItem | null = null;
    for (let j = 0; j < existingList.length; j++) {
      if (existingList[j].title.trim() === parsed.title && existingList[j].startMillis === parsed.startMillis) {
        existing = existingList[j];
        break;
      }
    }
    try {
      // 命中已有待办时沿用它的重复规则；新建仍写「不重复」。
      const updateRepeat = existing !== null ? ntfyUpdateRepeat(existing.repeat) : '不重复';
      const item = new TodoItem('', parsed.title, parsed.startMillis, parsed.durationMinutes, parsed.note, updateRepeat);
      if (existing !== null) {
        const same = ntfyContentSame(existing.title, existing.startMillis, existing.durationMinutes,
          existing.note, existing.repeat, parsed.title, parsed.startMillis, parsed.durationMinutes, parsed.note);
        if (same) {
          res.dropped++;
        } else {
          const r = await updateTodoWithLedger(ctx, existing.id, item, '', 'ntfy', 0);
          if (r.ok) {
            res.wrote++;
          } else {
            failed = true;
            break;
          }
        }
      } else {
        const r = await addTodoWithLedger(ctx, item, '', 'ntfy', 0);
        if (r.ok) {
          res.wrote++;
          existingList.push(new TodoItem(r.eventId, parsed.title, parsed.startMillis, parsed.durationMinutes,
            parsed.note, '不重复'));
        } else {
          failed = true;
          break;
        }
      }
    } catch (e4) {
      failed = true;
      break;
    }
    if (msg.timeSeconds > newest) {
      newest = msg.timeSeconds;
    }
  }

  if (failed) {
    // 有没写成功的：不推进游标（下次重拉整批；已写成功的重复消息由同标题+开始时间去重跳过）
    res.ok = false;
    res.summary = '补查：拉到 ' + res.fetched.toString() + ' 条，写进日历 ' + res.wrote.toString() +
      ' 条，没写 ' + res.dropped.toString() + ' 条；有没写成功的，游标没推进，下次会重试';
    await writeSummary(ctx, res.summary);
    return res;
  }

  // 整批成功收尾：推进该主题的游标
  try {
    if (take.length > 0) {
      await p.put(sKey, newest);
    } else if (stored <= 0) {
      await p.put(sKey, nowSec);
    }
    await p.flush();
  } catch (e5) {
    // 游标写失败：下次会重拉整批；重复消息由「同标题+开始时间」去重兜底，不会重复建
  }
  if (res.fetched === 0) {
    res.summary = '补查：没有新消息';
  } else {
    res.summary = '补查：拉到 ' + res.fetched.toString() + ' 条，写进日历 ' + res.wrote.toString() +
      ' 条，没写 ' + res.dropped.toString() + ' 条';
  }
  await writeSummary(ctx, res.summary);
  return res;
}

async function writeSummary(ctx: common.UIAbilityContext, text: string): Promise<void> {
  try {
    const p = await getPrefs(ctx);
    await p.put(NtfyKeys.lastSummary, text);
    await p.put(NtfyKeys.lastAt, Date.now());
    await p.flush();
  } catch (e) {
    // ignore
  }
}
